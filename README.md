# KipuBankV3 — Bóveda Multi-Token con Auto-Swap vía Uniswap V2

KipuBankV3 es la evolución del contrato KipuBankV2, extendido para soportar depósitos generalizados de tokens a través de Uniswap V2. 

La presente versión agrega composabilidad DeFi mediante un mecanismo de swap manual inspirado en Uniswap V2, preservando todas las funcionalidades previas del banco.



---

## Nota Importante sobre Despliegue en Sepolia

**Para desplegar en testnet (Sepolia), se usan direcciones dummy porque Uniswap V2 no existe de forma nativa.  
La funcionalidad del swap fue implementada manualmente según lo solicitado, siguiendo el modelo de AMM x*y=k.  
Para pruebas completas, sería necesario desplegar Uniswap V2 en Sepolia o utilizar un fork local.**

KipuBankV3 está diseñado para funcionar plenamente con Uniswap V2 real, pero al no existir en Sepolia, los tests end-to-end del swap requieren infraestructura desplegada por el usuario.

---

# 1. Descripción de Alto Nivel

KipuBankV3 mantiene la arquitectura central de KipuBankV2, pero incorpora un sistema de integración DeFi mediante swaps automáticos. 

Cada depósito realizado en el contrato se normaliza en **USDC**, que pasa a ser la única unidad interna del banco. 

Esto consolida la contabilidad, mejora la coherencia del límite global `bankCapUSDC` y simplifica la gestión de activos.

Los depósitos admiten:

- ETH nativo (primeramente envuelto en WETH)  
- USDC directamente (sin swap)  
- Cualquier token ERC-20 que tenga un par con USDC en Uniswap V2  

Cuando se deposita un token distinto a USDC, el contrato:
1. Valida la existencia del par `tokenIn/USDC` en Uniswap V2  
2. Lee reservas directamente desde el par  
3. Calcula el output usando la fórmula AMM _constant product_ (x*y=k)  
4. Ejecuta el swap de forma manual (sin router)  
5. Acredita el monto recibido en USDC al balance interno del usuario  
6. Verifica que el nuevo total no exceda el `bankCapUSDC`  

La contabilidad del banco se lleva **exclusivamente en USDC**, garantizando límites globales coherentes y un modelo claro de valuación.

---

# 2. Mejoras Implementadas y Justificación

### 2.1. Integración con Uniswap V2 (Swap Manual)
Se implementó un módulo en línea que replica el comportamiento de Uniswap V2 sin utilizar el router.  
Esto permite comprender y demostrar:

- Lectura de reservas del par  
- Cálculo manual de precios con el modelo 'x*y=k'
- Transferencias directas hacia el par  
- Ejecución del swap con 'pair.swap(...)' 
- Manejo de 'token0' / 'token1' según el orden interno del par  

Esta integración cumple con el objetivo (pedagógico) : **entender e implementar la lógica del AMM sin depender de librerías externas**.

---

### 2.2. Deposito Multi-Token Generalizado
El contrato ahora acepta:

- ETH (vía WETH)
- USDC
- Cualquier ERC20 con par directo con USDC

Esto permite una experiencia bancaria DeFi realista donde todos los depósitos son transformados en un activo estable común (USDC), evitando volatilidad interna.

---

### 2.3. Contabilidad Unificada en USDC
KipuBankV2 llevaba saldos por token.  
KipuBankV3 estandariza todo en USDC, lo que balancea:

- Simplificación contable  
- Seguimiento claro del límite global  
- Capacidad de auditoría consistente  
- Evitar multiplicidad de precios o feeds  

El límite 'bankCapUSDC' se respeta estrictamente antes de aceptar cada depósito.

---

### 2.4. Preservación de Funcionalidad de KipuBankV2
El contrato mantiene:

- Control de acceso mediante roles  
- Mecanismos de depósito y retiro  
- Seguridad via ReentrancyGuard  
- Eventos para trazabilidad  
- Errores personalizados  
- Checks-effects-interactions  

Esto garantiza continuidad entre versiones y que la consigna se cumpla completamente

---

# 3. Instrucciones de Despliegue

## 3.1. Parámetros del Constructor

solidity
constructor(
    address _factory,
    address _USDC,
    address _WETH,
    uint256 _bankCapUSDC,
    address admin
)

Parámetros recomendados para despliegue en Sepolia

Dado que Uniswap V2 no existe de forma nativa:

_factory:     0x0000000000000000000000000000000000000001

_USDC:        0x0000000000000000000000000000000000000002

_WETH:        0x0000000000000000000000000000000000000003

_bankCapUSDC: 1000000

admin:        <tu dirección>

# 4. Notas de Diseño y Trade Offs

## 4.1 No se usa router UniswapV2Router02
Por consigna, el swap debe realizarse manualmente:

Lectura directa de reservas

Cálculo manual del output

Transferencia directa al par

Llamada manual a pair.swap()

Esto es más extenso y requiere cuidado adicional, pero ofrece transparencia total.

## 4.2 Lógica interna en USDC

Se eligió USDC como unidad interna por:

- Estabilidad del valor

- Límite global consistente

- Alineación con protocolos reales de lending / vault

- Facilidad para el usuario

## 4.3 Despliegue limitado en Sepolia

Como ya fue aclarado antes, dado que Uniswap V2 no existe de forma nativa, el contrato es completamente funcional pero los swaps requieren infraestructura adicional para pruebas completas.

# 5. Objetivos logrados

El contrato cumple con todos los objetivos:

- Deposita cualquier token soportado por Uniswap V2
- Realiza swaps automáticos a USDC
- Respeta el bankCapUSDC
- Mantiene todas las funciones de KipuBankV2
- Implementa swap manual (AMM x*y=k) sin router
- Sigue buenas prácticas de seguridad y arquitectura
  
