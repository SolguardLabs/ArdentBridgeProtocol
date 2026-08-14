# Observabilidad y reconciliación

## Señales

| Señal | Fuente | Alerta |
| --- | --- | --- |
| Pausas y rutas | `ArdentBridge`, `AssetRegistry` | Cambio fuera de timelock |
| Volumen y capacidad | `DailyRateLimiter` | Uso alto o divergencia de bruto/neto |
| Receipts pendientes | `BridgeReceipt` | Edad superior a SLA |
| Accounting | `BridgeAccounting` | Breakdown inconsistente |
| Reservas | `ReserveVault` + ERC-20 | Balance inferior a locked |
| Supply wrapped | `ArdentWrappedAsset` | Diferencia con backing remoto |
| Operadores | `OperatorRegistry` | Stale, jailed o quorum degradado |
| Attestations | `SettlementVerifier` | Replay o epoch incorrecto |
| Checkpoint | `BridgeCheckpointRegistry` | Digest actual diferente |

## Claves idempotentes

Los indexadores usan `(chainId, contract, blockNumber, transactionIndex, logIndex)` y toleran
reorganizaciones hasta la profundidad aprobada. Los identificadores económicos son:

- inbound: `messageId` y clave `(sourceDomain, sourceBridge, nonce)`;
- outbound: `transferId` y `receiptTokenId`;
- ejecución remota: `(remoteDomain, remoteBridge, remoteTxHash)`;
- attestation: digest EIP-712 con epoch;
- reconciliación: `(registry, sequence, checkpointDigest)`.

## Checkpoint

El keeper suministra:

- `remoteStateRoot`: raíz o digest del corte remoto;
- `configurationDigest`: hash canónico de rutas, roles, operadores, límites y fees.

`capture` añade el digest local y el checkpoint anterior. Antes de una operación sensible,
`requireCurrent(sequence)` demuestra que el estado local no cambió desde la aprobación. Un cambio
legítimo exige una reconciliación nueva; nunca se reutiliza una aprobación antigua.

## Panel operativo

```mermaid
flowchart LR
    E["Eventos on-chain"] --> I["Indexador idempotente"]
    R["Estado remoto"] --> X["Reconciliador"]
    I --> X
    X --> P["Panel por asset / dominio"]
    X --> C["Checkpoint"]
    P --> A["Alertas"]
    C --> A
```

Por asset muestra:

- gross/net/fee y operaciones por estado;
- gross minted/burned, capacity used y remaining;
- supply, backing, locked reserve y surplus;
- pending receipts por edad;
- epoch, peso activo/elegible y quorum requerido;
- revisión de asset, policy y fee;
- tier del escenario y último checkpoint.

## Reconciliación diaria

1. Fijar bloque local y corte remoto.
2. Reproducir receipts desde eventos y comparar con storage.
3. Sumar accounting por asset y global.
4. Comparar reserve book con balance ERC-20.
5. Comparar supply wrapped con backing remoto.
6. Validar buckets y revisiones.
7. Calcular escenarios y quorum estresado.
8. Capturar checkpoint y archivar inputs.

Un estado saludable exige coherencia simultánea de capital, finalidad, liveness, límites y
autoridad; ninguna señal individual basta.
