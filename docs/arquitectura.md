# Arquitectura y fronteras de confianza

## Topología

Ardent separa la decisión de finalidad remota de la ejecución local. Los operadores observan otro
dominio y firman un payload; `SettlementVerifier` valida el quorum, pero solo `ArdentBridge` puede
consumir la attestation y mover valor.

```mermaid
flowchart TB
    subgraph Remote["Dominio remoto"]
        RE["Evento final"]
        RS["Raíz reconciliada"]
    end
    subgraph Operators["Plano de operadores"]
        O1["Operador A"]
        O2["Operador B"]
        ON["Operador N"]
        OR["OperatorRegistry"]
        SV["SettlementVerifier"]
    end
    subgraph Local["Dominio local"]
        B["ArdentBridge"]
        AR["AssetRegistry"]
        L["DailyRateLimiter"]
        V["ReserveVault"]
        W["Wrapped assets"]
        RC["Receipts"]
        AC["Accounting"]
    end
    RE --> O1 & O2 & ON
    O1 & O2 & ON --> SV
    OR --> SV
    SV --> B
    B --> AR & L & V & W & RC & AC
    RS --> CP["CheckpointRegistry"]
    Local --> CP
```

## Componentes

### Coordinador

`ArdentBridge` valida pausa direccional, estructura del mensaje, deadline, ruta, endpoint, nonce,
quórum, límites y fee. La mutación es no reentrante. Los identificadores de ejecución remota se
separan por `(remoteDomain, remoteBridge, remoteTxHash)`.

### Registro de activos

`AssetRegistry` reserva tokens y rutas para impedir asignaciones ambiguas. Token, modo y decimales
son inmutables; dominio, asset remoto, bounds y direcciones se actualizan atómicamente con una
revisión creciente.

### Custodia

`ReserveVault` mide deltas reales en `lockFrom`, mantiene `lockedBalance` y limita retiros de
gobierno al surplus. `ArdentWrappedAsset` restringe mint/burn al bridge y separa pausa de guardian y
reanudación de governor.

### Consenso

`OperatorRegistry` conserva peso activo en el denominador incluso cuando un operador está jailed o
stale. `SettlementVerifier` usa ceiling division, mínimo absoluto, firmas ordenadas y consumo único
del digest.

### Evidencia

`BridgeReceipt` registra dirección, estado y datos económicos. `BridgeAccounting` mantiene totals
por activo y globales. `BridgeCheckpointRegistry` enlaza configuración, bucket, accounting,
reservas, operador, quorum, pausas y raíz remota.

```text
Cₙ = keccak256(domain, chainId, registry, n, assetId, stateₙ,
               remoteRootₙ, configₙ, Cₙ₋₁, block, timestamp, version)
```

## Fronteras de confianza

| Frontera | Supuesto | Control |
| --- | --- | --- |
| Finalidad remota | Operadores honestos por peso | Quórum, epoch y EIP-712 |
| Relayer | No confiable | Verificación completa on-chain |
| Token canónico | ERC-20 sin rebase ni fee | Delta exacto de balance |
| Ruta | Configuración aprobada | Asset ID, dominio, endpoint y revisión |
| Datos remotos | Raíz reconciliada | Checkpoint enlazado |
| Automatización | Cuenta limitada | `KEEPER_ROLE`, alertas y rotación |
| Gobierno | Multisig y proceso | Timelock, predecessor y guardian |

## Estados

```mermaid
stateDiagram-v2
    [*] --> Operativo
    Operativo --> InboundPausado: guardian
    Operativo --> OutboundPausado: guardian
    InboundPausado --> Operativo: governor
    OutboundPausado --> Operativo: governor
    Operativo --> ActivoSuspendido: guardian
    ActivoSuspendido --> Operativo: cambio demorado + reconciliación
```

La pausa global y la pausa de activo son capas independientes; la reanudación requiere comprobar
operadores, backing, límites, receipts pendientes y checkpoint actual.
