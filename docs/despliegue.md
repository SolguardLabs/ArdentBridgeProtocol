# Despliegue y configuración

## Precondiciones

- Commit revisado y pipeline CI verde.
- RPC, chain ID y explorador verificados por dos operadores.
- Multisigs de admin, guardian, keeper y treasury aprobadas.
- Dominios, endpoints y assets remotos confirmados fuera de banda.
- Token canónico revisado para detectar rebase, fee o callbacks no soportados.
- Pesos, quorum, heartbeat, límites y fees versionados.

## Variables

| Variable | Función |
| --- | --- |
| `PRIVATE_KEY` | Cuenta efímera de despliegue |
| `ARDENT_ADMIN` | Admin definitivo |
| `ARDENT_GUARDIAN` | Pausas operativas |
| `ARDENT_KEEPER` | Checkpoints |
| `ARDENT_TREASURY` | Receptor de fees |
| `ARDENT_TREASURY_ADMIN` | Administración financiera |
| `ARDENT_RECEIPT_BASE_URI` | Metadata de recibos |
| `ARDENT_HEARTBEAT_TIMEOUT` | Liveness de operadores |
| `ARDENT_QUORUM_BPS` | Umbral relativo |
| `ARDENT_MINIMUM_QUORUM_WEIGHT` | Suelo absoluto |
| `ARDENT_GOVERNANCE_DELAY` | Delay mínimo |
| `ARDENT_GOVERNANCE_GRACE` | Ventana de ejecución |

`.env.example` contiene el esquema sin direcciones de red.

## Secuencia

```bash
bash scripts/ci.sh
cp .env.example .env
# completar y revisar .env fuera del historial
source .env

forge script script/DeployArdent.s.sol:DeployArdent \
  --rpc-url "$RPC_URL" \
  --broadcast \
  --verify
```

Ejecuta primero sin `--broadcast` y compara direcciones, calldata y coste. La difusión requiere dos
operadores y una copia del artefacto de simulación.

```mermaid
flowchart TD
    A["Desplegar módulos"] --> B["Verificar bytecode e inmutables"]
    B --> C["Configurar dominio y bridge remoto"]
    C --> D["Registrar activos y reservas"]
    D --> E["Configurar fees y límites"]
    E --> F["Registrar operadores inactivos"]
    F --> G["Activar operadores y comprobar quorum"]
    G --> H["Transferir roles y retirar desplegador"]
    H --> I["Prueba mínima por dirección"]
    I --> J["Checkpoint inicial"]
```

El script asigna `GOVERNOR`, `ASSET_ADMIN` y `OPERATOR_ADMIN` al timelock; `BRIDGE_ROLE` solo al
coordinador; guardian, keeper y treasury a las cuentas configuradas. Si admin difiere del
desplegador, transfiere default admin y governor y retira ambos permisos del desplegador.

## Validaciones posteriores

- Bytecode y argumentos coinciden con el commit publicado.
- Todos los módulos apuntan al mismo access manager.
- Bridge, verifier, registry, receipt, vault y accounting correctos.
- `BRIDGE_ROLE` no pertenece a EOA alguna.
- Timelock puede programar, ejecutar y cancelar una operación.
- Operadores activos alcanzan quorum absoluto y relativo.
- Cada ruta es única y sus bounds corresponden al activo.
- Fee, mint y burn limit parten de la configuración aprobada.
- Flujo mínimo genera receipt y accounting esperados.
- Primer checkpoint verifica el estado actual.

## Reversión

Los contratos no son actualizables. Una configuración incorrecta se contiene mediante pausas y
retiro de autoridad. Una migración requiere despliegue nuevo, reconciliación de receipts, plan de
reserva/supply y coordinación explícita con el dominio remoto.
