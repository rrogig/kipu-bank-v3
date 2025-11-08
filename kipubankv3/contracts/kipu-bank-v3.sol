// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/**
 * @title KipuBankV3 — bóveda multi-token con auto-swap vía Uniswap V2 y contabilidad interna en USDC
 * @author
 * @notice Versión extendida de KipuBankV2:
 *         - Acepta cualquier token que tenga par directo con USDC en Uniswap V2
 *         - Ejecuta swap manual (sin router) usando fórmula x*y=k
 *         - Deposita siempre en USDC
 *         - Mantiene bank cap global en USDC
 */

import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IUniswapV2Factory} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Factory.sol";
import {IUniswapV2Pair} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Pair.sol";

contract KipuBankV3 is AccessControl, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /*//////////////////////////////////////////////////////////////
                                ERRORES
    //////////////////////////////////////////////////////////////*/
    error MontoCero();
    error SaldoInsuficiente(uint256 disponible, uint256 solicitado);
    error TokenSinParUSDC();
    error SwapFallido();
    error LimiteBancoExcedido(uint256 nuevoTotal, uint256 cap);

    /*//////////////////////////////////////////////////////////////
                                  ROLES
    //////////////////////////////////////////////////////////////*/
    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");

    /*//////////////////////////////////////////////////////////////
                                 STORAGE
    //////////////////////////////////////////////////////////////*/

    /// @notice dirección de USDC (token interno del banco)
    address public immutable USDC;

    /// @notice dirección de WETH
    address public immutable WETH;

    /// @notice Factory Uniswap V2 (para obtener pares)
    IUniswapV2Factory public immutable FACTORY;

    /// @notice Límite global del banco en USDC (6 decimales)
    uint256 public immutable bankCapUSDC;

    /// @notice Total depositado en USDC
    uint256 public totalDepositedUSDC;

    /// @notice saldo de cada usuario, siempre en USDC
    mapping(address => uint256) private balances;

    /*//////////////////////////////////////////////////////////////
                                  EVENTOS
    //////////////////////////////////////////////////////////////*/
    event DepositUSDC(address indexed user, uint256 amount);
    event DepositToken(address indexed user, address tokenIn, uint256 amountIn, uint256 amountUSDC);
    event WithdrawUSDC(address indexed user, uint256 amount);
    event SwapExecuted(address indexed user, address tokenIn, uint256 amountIn, uint256 amountOutUSDC);

    /*//////////////////////////////////////////////////////////////
                                CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/
    constructor(
        address _factory,
        address _USDC,
        address _WETH,
        uint256 _bankCapUSDC,
        address admin
    ) 
    {
        require(admin != address(0), "admin cero");
        FACTORY = IUniswapV2Factory(_factory);
        USDC = _USDC;
        WETH = _WETH;
        bankCapUSDC = _bankCapUSDC;

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(ADMIN_ROLE, admin);
    }

    /*//////////////////////////////////////////////////////////////
                              MODIFICADORES
    //////////////////////////////////////////////////////////////*/
    modifier montoValido(uint256 amount) {
        if (amount == 0) revert MontoCero();
        _;
    }

    /*//////////////////////////////////////////////////////////////
                               FUNCIONES
    //////////////////////////////////////////////////////////////*/

    /// ---------------------------------------------------------------------
    /// DEPÓSITOS
    /// ---------------------------------------------------------------------

    /**
    * @notice Funcion interna
    */

    function _depositUSDC_internal(address user, uint256 amount) 
    internal {
        IERC20(USDC).safeTransferFrom(user, address(this), amount);
        _creditar(user, amount);
        emit DepositUSDC(user, amount);
    }

    /**
     * @notice Deposita USDC directamente
     */
    function depositUSDC(uint256 amount)
        external
        nonReentrant
        montoValido(amount)
    {
        _depositUSDC_internal(msg.sender, amount);
    }


    /**
     * @notice Deposita un token ERC20 cualquiera que tenga par con USDC.
     *         El token será swapeado manualmente a USDC.
     */
    function depositERC20(address token, uint256 amount)
        external
        nonReentrant
        montoValido(amount)
    {
        if (token == USDC) {
            _depositUSDC_internal(msg.sender, amount);
            return;
        }

        // Transferimos el token al contrato
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);

        // Hacemos el swap token -> USDC
        uint256 amountUSDC = _swapTokenToUSDC(token, amount);

        // Acreditamos al usuario
        _creditar(msg.sender, amountUSDC);

        emit DepositToken(msg.sender, token, amount, amountUSDC);
    }

    /**
     * @notice Deposita ETH, lo wrapea a WETH, luego swapea WETH->USDC
     */
    function depositETH()
        external
        payable
        nonReentrant
        montoValido(msg.value)
    {
        uint256 amountETH = msg.value;

        // Wrap manual de ETH -> WETH
        (bool ok, ) = WETH.call{value: amountETH}("");
        require(ok, "wrap fallo");

        // swap WETH -> USDC
        uint256 amountUSDC = _swapTokenToUSDC(WETH, amountETH);

        _creditar(msg.sender, amountUSDC);

        emit DepositToken(msg.sender, WETH, amountETH, amountUSDC);
    }

    /// ---------------------------------------------------------------------
    /// RETIROS
    /// ---------------------------------------------------------------------

    function withdrawUSDC(uint256 amount)
        external
        nonReentrant
        montoValido(amount)
    {
        uint256 bal = balances[msg.sender];
        if (amount > bal) revert SaldoInsuficiente(bal, amount);

        balances[msg.sender] = bal - amount;
        totalDepositedUSDC -= amount;

        IERC20(USDC).safeTransfer(msg.sender, amount);

        emit WithdrawUSDC(msg.sender, amount);
    }

    /*//////////////////////////////////////////////////////////////
                         SWAP MANUAL UNISWAP V2
    //////////////////////////////////////////////////////////////*/

    function _getReservesAndDirection(address tokenIn)
        internal
        view
        returns (
            address pair,
            uint256 reserveIn,
            uint256 reserveOut,
            bool token0IsTokenIn
        )
    {
        pair = FACTORY.getPair(tokenIn, USDC);
        if (pair == address(0)) revert TokenSinParUSDC();

        IUniswapV2Pair p = IUniswapV2Pair(pair);

        (uint112 r0, uint112 r1, ) = p.getReserves();
        address token0 = p.token0();

        token0IsTokenIn = (token0 == tokenIn);

        reserveIn = token0IsTokenIn ? r0 : r1;
        reserveOut = token0IsTokenIn ? r1 : r0;
    }

function _computeAmountOut(
    uint256 amountIn,
    uint256 reserveIn,
    uint256 reserveOut
)
    internal
    pure
    returns (uint256 amountOut)
{
    // Fórmula Uniswap V2
    uint256 amountInWithFee = amountIn * 997;
    uint256 numerator = amountInWithFee * reserveOut;
    uint256 denominator = reserveIn * 1000 + amountInWithFee;

    amountOut = numerator / denominator;
    if (amountOut == 0) revert SwapFallido();
}
function _executeSwap(
    address pair,
    address tokenIn,
    uint256 amountIn,
    uint256 amountOutUSDC,
    bool token0IsTokenIn
)
    internal
{
    // 1. Transferimos tokenIn al par
    IERC20(tokenIn).safeTransfer(pair, amountIn);

    // 2. Preparamos los outputs
    uint256 amount0Out = token0IsTokenIn ? 0 : amountOutUSDC;
    uint256 amount1Out = token0IsTokenIn ? amountOutUSDC : 0;

    // 3. Ejecutamos el swap
    IUniswapV2Pair(pair).swap(amount0Out, amount1Out, address(this), "");
}
function _swapTokenToUSDC(address tokenIn, uint256 amountIn)
    internal
    returns (uint256 amountOutUSDC)
{
    (
        address pair,
        uint256 reserveIn,
        uint256 reserveOut,
        bool token0IsTokenIn
    ) = _getReservesAndDirection(tokenIn);

    // Calculamos el output
    amountOutUSDC = _computeAmountOut(amountIn, reserveIn, reserveOut);

    // Ejecutamos swap
    _executeSwap(pair, tokenIn, amountIn, amountOutUSDC, token0IsTokenIn);

    emit SwapExecuted(msg.sender, tokenIn, amountIn, amountOutUSDC);
}

    /*//////////////////////////////////////////////////////////////
                          CONTABILIDAD / CAP
    //////////////////////////////////////////////////////////////*/

    function _creditar(address user, uint256 amountUSDC) internal {
        uint256 nuevoTotal = totalDepositedUSDC + amountUSDC;

        if (nuevoTotal > bankCapUSDC)
            revert LimiteBancoExcedido(nuevoTotal, bankCapUSDC);

        totalDepositedUSDC = nuevoTotal;
        balances[user] += amountUSDC;
    }

    /*//////////////////////////////////////////////////////////////
                             VISTAS
    //////////////////////////////////////////////////////////////*/

    function balanceOf(address user) external view returns (uint256) {
        return balances[user];
    }

    function getTotalDepositedUSDC() external view returns (uint256) {
        return totalDepositedUSDC;
    }

    receive() external payable {
        revert("Use depositETH()");
    }
}
