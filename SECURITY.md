# Política de Seguridad

## Modelo de confianza

Ardent Bridge Protocol separa gobierno, respuesta de emergencia, administración de
activos, administración de operadores, tesorería y ejecución del bridge mediante roles
independientes. Un mensaje remoto solo se ejecuta cuando alcanza el peso de quórum activo
y queda ligado al chain ID, contrato verificador, epoch de operadores y payload exacto.

Los operadores constituyen la fuente de finalidad remota. Las ventanas de flujo, las
pausas direccionales, los límites por transferencia y la contabilidad por activo reducen
la exposición operativa ante degradaciones del conjunto.

## Invariantes esperadas

- Un payload firmado solo puede consumirse una vez.
- Una operación inbound caducada o de un dominio distinto no cambia balances.
- Cada mint y burn solo puede originarse desde el coordinador autorizado.
- La suma entregada al usuario y la comisión coincide con el importe bruto confirmado.
- Una salida solo se finaliza después de existir como recibo pendiente.
- Una salida cancelada por quórum queda en estado terminal y restaura el valor reembolsable.
- El vault solo libera activos registrados mediante una instrucción válida del bridge.
- Las políticas de flujo de un activo no alteran contadores de otro activo.
- Las pausas de entrada y salida son independientes y aplican antes de mover valor.
- Los cambios de operadores invalidan attestations creadas para un epoch diferente.

## Validación automatizada

La suite Foundry incluye pruebas unitarias, flujos integrados, fuzzing de importes y
propiedades de supply, replay, permisos, receipts y custodia. El pipeline ejecuta formato,
compilación y todos los tests en cada push y pull request.

Ejecutar localmente:

```bash
bash scripts/ci.sh
```

## Dependencias

El código de producción no importa contratos externos. `forge-std` se usa exclusivamente
en pruebas y scripts. Las versiones del compilador, EVM y optimizador están fijadas en
`foundry.toml`. Los cambios de toolchain o dependencia deben pasar la suite completa.

## Alcance de revisión

Una revisión debe cubrir como mínimo:

- separación de roles y procedimientos de rotación;
- dominio de firmas, orden de signers, quórum y protección de replay;
- transiciones de receipts y coherencia entre gross, net y fee;
- ventanas por activo y cambios de política;
- supply wrapped, custodia local y conciliación contable;
- pausas, reentrancia, expiraciones y transferencias ERC-20 no estándar.

## Reportes

Los reportes internos deben incluir impacto económico, precondiciones, traza de llamadas,
estado inicial mínimo, reproducción determinista y una propuesta de test de regresión. No
se deben publicar detalles técnicos hasta que el equipo responsable confirme la recepción
y el plan de corrección.
