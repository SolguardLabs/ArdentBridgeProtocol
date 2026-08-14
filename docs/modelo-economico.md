# Modelo económico

## Transferencia y fees

Para un importe bruto `G`, `FeeController` calcula una comisión proporcional con redondeo hacia
arriba y aplica mínimos/máximos configurados:

```text
proportional = ceil(G × feeBps / 10_000)
fee = min(max(proportional, minimumFee), maximumFee)
net = G - fee
```

Si `fee >= G`, la ruta se rechaza. En inbound, el neto se entrega al receptor y la comisión a
tesorería. En outbound, el importe bruto se quema o bloquea antes de registrar el receipt.

## Custodia y supply

| Modo | Inbound | Outbound | Cancelación outbound |
| --- | --- | --- | --- |
| MintBurn | Mint neto + fee | Burn bruto | Mint neto + fee |
| LockRelease | Release neto + fee | Lock bruto, release fee | Refund neto |

Para `LockRelease`:

```text
tokenBalance(vault) >= lockedBalance
surplus = tokenBalance(vault) - lockedBalance
```

Solo el surplus puede salir por gobierno. Para `MintBurn`, supply local y backing remoto deben
compararse con la misma unidad decimal y el mismo corte temporal.

## Ventanas diarias

Cada asset mantiene un bucket UTC:

```text
grossMinted' = grossMinted + inboundAmount
grossBurned' = grossBurned + outboundAmount
credit = min(outboundAmount × counterflowCreditBps / 10_000, capacityUsed)
capacityUsed' = capacityUsed + inboundAmount - credit
```

La admisión de mint consulta la capacidad restante; la telemetría y el motor de riesgo conservan
además el volumen bruto. En cancelación se restaura el crédito exacto guardado al abrir el receipt.

Ejemplo de operación:

```text
dailyMintLimit = 1,000,000
capacityUsed inicial = 700,000
burn = 200,000
counterflowCreditBps = 5,000
credit aplicado = 100,000
capacityUsed posterior = 600,000
remainingMint = 400,000
```

## Quórum económico

```text
relative = ceil(totalActiveWeight × quorumBps / 10_000)
required = max(relative, minimumQuorumWeight)
```

Los operadores stale o jailed no aportan firma, pero su peso permanece en `totalActiveWeight`.
Esto convierte una degradación amplia en indisponibilidad visible, no en reducción automática del
umbral económico.

## Escenarios

El motor recibe activos y obligaciones:

```text
stressedAssets = canonicalReserves × (1 - canonicalHaircut)
               + remoteBacking × (1 - remoteHaircut)

contingentInbound = ceil(pendingInbound × inboundFailureBps / 10_000)
liabilities = wrappedSupply + pendingOutboundRefunds + contingentInbound
coverage = stressedAssets × 10_000 / liabilities
```

El peso elegible estresado aplica `operatorFailureBps`. El score pondera haircut canónico (25 %),
haircut remoto (25 %), fallo inbound (20 %) y pérdida de operadores (30 %).

| Condición | Nivel |
| --- | --- |
| Score bajo, uso < 70 %, cobertura y quorum sanos | Core |
| Score ≥ 2.500 o uso ≥ 70 % | Standard |
| Score ≥ 6.000 o uso ≥ 90 % | Elevated |
| Déficit, quorum inalcanzable o flujo bruto sobre límite | Restricted |

## Reconciliación

Para cada asset y corte:

```text
accounting.grossAmount = suma de operaciones registradas
accounting.pendingAmount = suma de receipts Pending
reserve.lockedBalance <= balance real del vault
wrappedSupply <= backing remoto reconciliado según política
checkpoint.stateDigest = currentStateDigest(assetId)
```

Las diferencias bloquean aumentos de capacidad y activación de nuevas rutas.
