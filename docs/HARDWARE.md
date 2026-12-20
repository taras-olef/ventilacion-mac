# Cómo controla Brisa los ventiladores (notas técnicas)

Apple no documenta el SMC (System Management Controller). Todo lo de aquí procede
de investigación pública de la comunidad (ver `CREDITS.md`) y se comprueba en
tiempo de ejecución: Brisa nunca da por hecho que una clave existe.

## Acceso

- Servicio IOKit `AppleSMC`, `IOConnectCallStructMethod` con el selector 2 y un
  bloque de parámetros de 80 bytes (`Sources/CBrisa/include/brisa.h`).
- Comandos internos: 9 = info de la clave (tipo y tamaño), 5 = leer, 6 = escribir,
  8 = clave por índice (para enumerar todas).
- Leer no necesita permisos. Escribir necesita root: por eso existe `brisad`.

## Claves de ventilador

| Clave | Tipo | Significado |
|---|---|---|
| `FNum` | `ui8 ` | número de ventiladores |
| `F<n>Ac` | `flt ` | RPM reales |
| `F<n>Mn` / `F<n>Mx` | `flt ` | RPM mínimas / máximas |
| `F<n>Tg` | `flt ` | RPM objetivo |
| `F<n>md` (M5+) / `F<n>Md` (M1–M4, Intel) | `ui8 ` | modo: 0 automático, 1 manual (3 = "system mode" en algunas generaciones) |
| `Ftst` | `ui8 ` | desbloqueo de diagnóstico, necesario en M1–M4 |
| `FS! ` | `ui16` | máscara de "forzado" en Intel antiguos |

En Apple Silicon `flt ` es little-endian.

## Secuencia para tomar el control

1. Escribir `1` en la clave de modo del ventilador.
2. Si el SMC responde `0x82` (rechazado en el estado actual) y existe `Ftst`:
   escribir `Ftst = 1`, esperar unos 2,5 s a que `thermalmonitord` suelte el control y
   reintentar el modo durante unos 10 s como máximo.
3. Escribir el objetivo en `F<n>Tg`.
4. Volver a escribirlo cada 10 s: el firmware puede recuperar el control sin avisar.

## Devolver el control

- Modo a `0` en cada ventilador que pusimos en manual y `Ftst = 0` si estaba activo.
- Brisa lo hace al cambiar a modo Sistema, al salir (SIGTERM/SIGINT), antes de dormir y al
  arrancar (por si una ejecución anterior se cerró de golpe). launchd reinicia el daemon si falla.

## Temperaturas

- **SMC**: se enumeran todas las claves y se quedan las que empiezan por `T` con un
  valor plausible (1–130 °C). El grupo se deduce del prefijo (`Tp`/`Te` CPU, `Tg` GPU,
  `Tm` memoria, `TH` SSD, `TB` batería, `Ta` flujo de aire, `Ts` carcasa…). Así un chip
  nuevo, como el M6, funciona sin tablas.
- **HID**: sensores con nombre (`PMU tdie*`, `pACC/eACC MTR Temp Sensor*`, `NAND CH0 temp`,
  `gas gauge battery`…) mediante la API privada `IOHIDEventSystemClient`.

## Mac nuevo (M6…): cómo ayudar

```bash
brisa debug fans          # claves de ventilador en bruto
brisa debug keys F        # todas las claves que empiezan por F
sudo brisa probe          # prueba real: sube al 60 %, mide y devuelve el control
```

Abre un issue con la salida y tu modelo (`sysctl hw.model`).
