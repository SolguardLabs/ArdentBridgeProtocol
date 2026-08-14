# Operación y respuesta

## Apertura de turno

1. Confirmar commit aprobado en `main`, `production` y tag operativo.
2. Leer pausas globales y direcciones por activo.
3. Revisar epoch, peso activo, peso elegible y heartbeats.
4. Reconciliar receipts pendientes con ejecuciones remotas.
5. Comparar supply wrapped, backing remoto, reservas y accounting.
6. Revisar `grossMinted`, `grossBurned`, `capacityUsed` y revisiones de política.
7. Ejecutar escenarios base, adverso y severo.
8. Capturar checkpoint con raíz remota y configuración aprobadas.

## Inbound

```mermaid
sequenceDiagram
    participant O as Operadores
    participant R as Relayer
    participant B as Bridge
    participant V as Verifier
    participant C as Capital
    O-->>R: firmas ordenadas del payload
    R->>B: submitInbound
    B->>V: verifyAndConsume
    V-->>B: digest + peso
    B->>C: mint o release
    B->>B: receipt final + accounting
```

Antes de presentar el mensaje se comprueban deadline, epoch y endpoint. Un relayer no debe mezclar
firmas producidas para otra revisión operativa aunque el payload económico parezca equivalente.

## Outbound

1. El usuario inicia y transfiere valor local.
2. El bridge guarda snapshot de ruta, día y crédito aplicado.
3. El receipt queda `Pending` y puede transferirse.
4. La ejecución remota se confirma con hash único y quorum.
5. Si falla, un quorum firma cancelación y el propietario actual recibe el refund.

La finalización y la cancelación son terminales. El hash remoto se separa por dominio y bridge para
evitar colisiones entre redes.

## Matriz de alertas

| Señal | Nivel | Acción inmediata |
| --- | --- | --- |
| Heartbeat próximo a timeout | Warning | Contactar y preparar reemplazo |
| Quórum estresado inalcanzable | Critical | Pausar entrada y finalización |
| Checkpoint no actual | Critical | Detener cambios y reconciliar |
| Backing bajo mínimo | Critical | Suspender activo |
| Receipt pendiente supera SLA | Warning | Verificar dominio remoto |
| Replay o nonce duplicado | Critical | Preservar evidencia y pausar ruta |
| Balance del vault bajo book | Emergency | Pausar ambas direcciones |

## Pausa y reanudación

Guardian puede pausar inbound, outbound, un asset, un wrapped token o reservas. La reanudación
pertenece a governor o al flujo demorado correspondiente.

Checklist de reanudación:

- causa y ventana temporal identificadas;
- operadores y epoch reconciliados;
- receipts pendientes clasificados;
- backing, supply y vault correctos;
- límites y fees versionados;
- escenarios sin `Restricted`;
- checkpoint nuevo y aprobado;
- operación de gobernanza ejecutada dentro de grace period.

## Cierre

Conserva por activo: volumen, fees, mint/burn, pending/finalized/cancelled, supply, reserva, backing,
bucket diario, epoch, quórum y checkpoint. Los hashes de fuentes externas deben resolver a
artefactos inmutables sin incluir secretos.
