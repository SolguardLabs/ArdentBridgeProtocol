# Ardent Bridge Protocol

![banner](./assets/banner.png)

Ardent Bridge Protocol es una implementación de referencia de un bridge multired para
activos fungibles. El protocolo representa activos remotos como tokens wrapped, custodia
activos originarios, valida attestations de un conjunto ponderado de operadores y emite
recibos transferibles para cada operación.

El repositorio usa Solidity y Foundry. Todos los componentes se ejecutan de forma local y
no requieren indexadores, oráculos HTTP ni servicios externos durante las pruebas.

## Componentes

- **ArdentBridge** coordina entradas, salidas, finalizaciones y cancelaciones remotas.
- **AssetRegistry** conserva la configuración y los límites operativos de cada activo.
- **OperatorRegistry** administra operadores ponderados, rotaciones y estado operativo.
- **SettlementVerifier** valida quórums y evita reutilizar attestations.
- **DailyRateLimiter** aplica ventanas de flujo independientes por activo.
- **BridgeReceipt** representa operaciones inbound y outbound mediante recibos ERC-721.
- **ReserveVault** custodia los activos cuyo origen es la cadena local.
- **ArdentWrappedAsset** implementa el activo wrapped con permisos de bridge y EIP-2612.
- **FeeController** calcula comisiones y **BridgeAccounting** mantiene telemetría económica.

## Modelo de activos

Cada activo se registra en uno de dos modos:

- `MintBurn`: una entrada confirmada crea representación wrapped y una salida la destruye.
- `LockRelease`: una salida bloquea el activo canónico local y una entrada confirmada lo
  libera desde el vault.

La configuración liga el activo a un dominio y una dirección remotos, fija precisión,
importe mínimo y máximo, estado de las direcciones y políticas de flujo y comisiones.

## Flujo inbound

1. Los operadores observan una operación final en el dominio de origen.
2. Firman el mensaje canónico que liga origen, activo, destinatario, importe y expiración.
3. Un relayer presenta el mensaje y las firmas al bridge.
4. El protocolo valida ruta, vigencia, epoch del conjunto y quórum ponderado.
5. El mensaje queda consumido y se ejecuta el mint o release correspondiente.
6. El bridge crea un recibo finalizado y actualiza la contabilidad del activo.

## Flujo outbound

1. El usuario indica activo, dominio de destino, receptor remoto e importe bruto.
2. El bridge quema wrapped tokens o bloquea activos canónicos según el modo.
3. Se registra un recibo pendiente con el importe neto y su comisión.
4. Los operadores ejecutan la contraparte remota y firman la confirmación.
5. Cualquier relayer presenta el quórum y el recibo pasa a estado finalizado.
6. Si la ejecución remota falla, un quórum puede firmar la cancelación y liberar el valor
   reembolsable del recibo pendiente.

## Requisitos

- Foundry 1.7 o posterior.
- Bash para los scripts de calidad. En Windows se recomienda Git Bash; WSL, Linux y macOS
  requieren un `forge` nativo disponible en `PATH`.

El compilador Solidity está fijado en `0.8.24` y el EVM en Cancun. `forge-std` se incluye
en `lib/` para que la suite de pruebas no dependa de una instalación global.

## Comandos

```bash
forge build
forge test
forge test -vvv
forge fmt --check
```

Los entrypoints reproducibles son:

```bash
bash scripts/tests.sh
bash scripts/ci.sh
```

Para desplegar una topología local completa:

```bash
forge script script/DeployArdent.s.sol:DeployArdent --broadcast --rpc-url "$RPC_URL"
```

## Estructura

```text
src/          contratos, tipos, librerías y módulos de protocolo
test/         pruebas unitarias, integración, fuzzing e invariantes
script/       despliegue reproducible de la topología
scripts/      entrypoints de tests y CI local
lib/          dependencias vendorizadas de desarrollo
.github/      CI y actualización de acciones
.vscode/      tareas y configuración recomendada del editor
```

## Estado

La implementación está preparada para simulación, revisión y pruebas de integración. Las
direcciones, dominios, operadores, quórums, políticas de fees y límites deben configurarse
para cada entorno antes de cualquier despliegue persistente.
