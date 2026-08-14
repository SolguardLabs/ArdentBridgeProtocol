# Política de seguridad

Ardent considera críticas la custodia, la emisión wrapped, las attestations, el replay, la
configuración de rutas y la autoridad operativa. Esta política define versiones atendidas, canal
privado y datos mínimos para investigar un comportamiento no esperado.

## Versiones atendidas

| Versión | Estado | Actualizaciones de seguridad |
| --- | --- | --- |
| `1.0.x` | Producción | Sí |
| `< 1.0.0` | No mantenida | No |

## Canal privado

Utiliza **Security → Private security advisory** en GitHub. No publiques detalles técnicos en
issues, discussions, pull requests ni redes sociales antes de confirmar la coordinación.

Incluye:

- commit, tag, cadena y direcciones afectadas;
- dominio remoto, asset ID, modo y configuración relevantes;
- precondiciones y secuencia mínima de transacciones;
- payload, epoch y propiedades de firmas sin claves privadas;
- balances, supply, reservas y receipts antes y después;
- impacto económico cuantificado;
- prueba reproducible sobre cuentas propias.

El objetivo de acuse de recibo es 72 horas. Clasificación, contención y publicación coordinada
dependen de reproducibilidad, alcance e impacto.

## Fronteras críticas

```mermaid
flowchart TD
    M["Mensaje remoto"] --> S["Dominio EIP-712 + epoch"]
    S --> Q["Quórum ponderado"]
    Q --> R["Replay y nonce"]
    R --> P["Ruta, bounds, fee y capacidad"]
    P --> C["Mint / burn / lock / release"]
    C --> A["Receipt y accounting"]
    G["Roles + timelock"] --> Q
    G --> P
    K["Checkpoints + monitorización"] --> P
    K --> A
```

Invariantes prioritarias:

1. Un payload aceptado no puede consumirse dos veces.
2. Mensaje, nonce y ejecución remota quedan separados por su dominio y endpoint.
3. El peso firmado alcanza el quórum del epoch exacto.
4. Mint, burn, lock y release solo se ejecutan desde el coordinador autorizado.
5. `gross = net + fee` para cada operación registrada.
6. Una cancelación restaura exactamente valor, accounting y crédito registrados.
7. El vault no entrega más de su obligación bloqueada y solo retira surplus real.
8. El supply wrapped y el backing remoto se reconcilian por activo.
9. Los cambios de configuración respetan roles, delay y grace period.
10. Los checkpoints enlazan estado local, raíz remota y configuración aprobada.

## Roles

| Rol | Facultades | Control recomendado |
| --- | --- | --- |
| `DEFAULT_ADMIN_ROLE` | Administración de roles | Multisig de máxima seguridad |
| `GOVERNOR_ROLE` | Gobernanza y reanudación | Timelock + multisig |
| `GUARDIAN_ROLE` | Pausas y cancelación administrativa | Multisig independiente |
| `ASSET_ADMIN_ROLE` | Rutas, activos y límites | Timelock |
| `OPERATOR_ADMIN_ROLE` | Conjunto, peso y liveness | Timelock |
| `KEEPER_ROLE` | Checkpoints y reconciliación | Automatización limitada |
| `TREASURY_ROLE` | Configuración de tesorería | Multisig financiera |
| `BRIDGE_ROLE` | Mutaciones coordinadas | Solo `ArdentBridge` |

No concentres admin, guardian y keeper en una clave. Verifica cada concesión on-chain antes de
retirar permisos temporales.

## Exclusiones operativas

No se procesarán avisos que requieran credenciales de terceros, ingeniería social, spam,
denegación de servicio contra infraestructura ajena o acciones irreversibles. No envíes activos ni
interactúes con cuentas que no controles para demostrar impacto.

## Validación

```bash
forge fmt --check
forge build --sizes
FOUNDRY_PROFILE=ci forge test -vvv
```

Consulta [Operación](./docs/operacion.md) y
[Observabilidad](./docs/observabilidad.md) para los controles de ejecución.
