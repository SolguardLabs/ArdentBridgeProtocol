# ArdentBridgeProtocol

![ArdentBridgeProtocol](./assets/banner.png)

[![CI](https://github.com/SolguardLabs/ArdentBridgeProtocol/actions/workflows/ci.yml/badge.svg)](https://github.com/SolguardLabs/ArdentBridgeProtocol/actions/workflows/ci.yml)
[![Solidity](https://img.shields.io/badge/Solidity-0.8.24-363636?logo=solidity)](https://docs.soliditylang.org/)
[![Foundry](https://img.shields.io/badge/Foundry-1.7.1-111111)](https://book.getfoundry.sh/)
[![License](https://img.shields.io/badge/License-MIT-f4e9d8)](./LICENSE)

Ardent es una infraestructura multired para transferir activos fungibles mediante custodia local,
representaciones wrapped y attestations de un conjunto ponderado de operadores. Cada transferencia
queda ligada a sus dominios, endpoints, epoch del conjunto, nonce y payload económico exacto.

La versión `1.0.0` separa coordinación, activos, reservas, límites, comisiones, operadores,
verificación, recibos, contabilidad, gobernanza y monitorización. La línea estable incluye un motor
determinista de estrés y checkpoints encadenados para reconciliar el estado local con raíces remotas.

## Arquitectura

```mermaid
flowchart LR
    U["Usuario / relayer"] --> B["ArdentBridge"]
    B --> AR["AssetRegistry"]
    B --> RL["DailyRateLimiter"]
    B --> FC["FeeController"]
    B --> SV["SettlementVerifier"]
    SV --> OR["OperatorRegistry"]
    B --> BR["BridgeReceipt"]
    B --> RV["ReserveVault"]
    B --> BA["BridgeAccounting"]
    B --> WA["ArdentWrappedAsset"]
    CP["BridgeCheckpointRegistry"] --> B
    CP --> AR
    CP --> RL
    CP --> OR
    RE["BridgeRiskEngine"] --> OPS["Riesgo y operaciones"]
    CP --> OPS
    TL["BridgeGovernanceTimelock"] -->|"cambios demorados"| AR
    TL --> RL
    TL --> OR
```

| Plano | Componentes | Responsabilidad |
| --- | --- | --- |
| Transferencia | `ArdentBridge` | Coordina inbound, outbound, finalización y cancelación |
| Activos | `AssetRegistry`, `WrappedAssetFactory` | Rutas, modos, bounds y representaciones locales |
| Custodia | `ReserveVault`, `ArdentWrappedAsset` | Lock/release y mint/burn |
| Consenso | `OperatorRegistry`, `SettlementVerifier` | Peso, liveness, epoch, EIP-712 y replay |
| Economía | `FeeController`, `DailyRateLimiter`, `BridgeAccounting` | Fees, capacidad y volúmenes acumulados |
| Control | `BridgeGovernanceTimelock`, `ProtocolAccessManager` | Roles, delays, cancelación y ejecución |
| Evidencia | `BridgeReceipt`, `BridgeCheckpointRegistry` | Recibos terminales y cadena de reconciliación |
| Riesgo | `BridgeRiskEngine` | Backing estresado, quórum, inflight y flujo bruto |

Consulta [Arquitectura](./docs/arquitectura.md) para las fronteras de confianza y la topología de
despliegue.

## Modos de activo

### MintBurn

Una entrada confirmada crea representación wrapped en la cadena local. Una salida destruye el
importe bruto antes de emitir el recibo pendiente. Si el quorum confirma una cancelación remota, el
bridge restaura el valor al propietario actual del recibo.

### LockRelease

Una salida bloquea el activo canónico en `ReserveVault`; una entrada confirmada libera reservas. El
vault mide el balance antes y después de cada entrada y no admite tokens que entreguen un importe
distinto al solicitado.

```mermaid
sequenceDiagram
    participant R as Relayer
    participant B as ArdentBridge
    participant V as SettlementVerifier
    participant A as Asset + Limits
    participant C as Custodia / Wrapped
    participant E as Receipt + Accounting
    R->>B: submitInbound(message, epoch, signatures)
    B->>B: valida dominio, endpoint, nonce y deadline
    B->>V: verifyAndConsume(payloadHash, epoch, signatures)
    V-->>B: peso firmado y digest consumido
    B->>A: valida ruta, bounds, fee y capacidad
    B->>C: mint o release
    B->>E: recibo final + asiento económico
```

## Firmas y finalidad

Las attestations usan EIP-712 y quedan separadas por `chainId`, dirección del verificador, payload y
epoch. Los operadores deben presentarse en orden estrictamente creciente; cada firma recuperada
debe coincidir con el operador declarado y aportar peso activo y fresco.

```text
requiredWeight = max(
  minimumQuorumWeight,
  ceil(totalActiveWeight × quorumBps / 10_000)
)
```

El denominador conserva el peso de operadores temporalmente no elegibles para impedir que una
degradación de liveness reduzca silenciosamente el quórum. Los cambios de conjunto avanzan el epoch
y dejan fuera las attestations anteriores.

## Economía y límites

Para una transferencia bruta `G`:

```text
fee = clamp(roundUp(G × feeBps / 10_000), minimumFee, maximumFee)
net = G - fee
```

`DailyRateLimiter` mantiene por activo y día UTC `grossMinted`, `grossBurned` y `capacityUsed`. La
política fija límites direccionales y un crédito de contraflujo. Los dashboards deben mostrar tanto
el volumen bruto como la capacidad neta.

El [modelo económico](./docs/modelo-economico.md) detalla fees, reservas, supply, capacidad diaria y
el score del motor de escenarios.

## Motor de riesgo

`BridgeRiskEngine.assess` combina:

- reservas canónicas y backing remoto tras haircuts;
- supply wrapped, inbound contingente y refunds pendientes;
- peso activo, peso elegible y pérdida de operadores;
- volumen bruto frente al límite diario;
- cobertura mínima exigida.

```solidity
BridgeRiskEngine.Assessment memory result = engine.assess(snapshot, stress);
```

El resultado contiene cobertura, shortfall, quórum estresado, utilización de mint, score, tier y un
digest reproducible. Quórum inalcanzable, déficit de cobertura o exceso de flujo bruto fuerzan
`Restricted`.

## Puesta en marcha

Requisitos:

- Foundry `1.7.1` o posterior compatible.
- Solidity `0.8.24`.
- Bash para los entrypoints reproducibles.

```bash
git clone --recurse-submodules https://github.com/SolguardLabs/ArdentBridgeProtocol.git
cd ArdentBridgeProtocol
cp .env.example .env
forge build --sizes
forge test
```

Pipeline local equivalente a CI:

```bash
bash scripts/ci.sh
```

Despliegue preparado, después de completar y revisar `.env`:

```bash
source .env
forge script script/DeployArdent.s.sol:DeployArdent \
  --rpc-url "$RPC_URL" --broadcast --verify
```

No se publican direcciones de red predefinidas. La [guía de despliegue](./docs/despliegue.md)
define la ceremonia de roles, configuración de dominios, activación de operadores y reconciliación
inicial.

## Documentación

- [Arquitectura y fronteras de confianza](./docs/arquitectura.md)
- [Modelo económico y escenarios](./docs/modelo-economico.md)
- [Operación y respuesta](./docs/operacion.md)
- [Despliegue y configuración](./docs/despliegue.md)
- [Observabilidad y reconciliación](./docs/observabilidad.md)
- [Política de seguridad](./SECURITY.md)

## Estado de versión

`main` representa la línea estable. `production` apunta al commit publicado. Los tags
`vMAJOR.MINOR.PATCH` son anotados y cada release conserva sus notas de entrega.

## Licencia

[MIT](./LICENSE).
