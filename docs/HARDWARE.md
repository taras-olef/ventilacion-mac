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

- Los sensores HID `PMU tcal` y `PMU2 tcal` son referencias de calibración: en el M6 marcan siempre
  51,8 °C. Brisa los descarta.

## MacBook Pro M6 (`Mac18,1`, macOS 27.3)

Salida de `brisa debug fans` con el ventilador parado:

| Clave | Tipo | Valor |
|---|---|---|
| `FNum` | `ui8 ` | 1 |
| `F0Ac` / `F0Tg` | `flt ` | 0 / 0 |
| `F0Mn` / `F0Mx` | `flt ` | 2000 / 8250 |
| `F0md` | `ui8 ` | 0 |
| `F0St` | `ui8 ` | 3 |
| `F0Md`, `Ftst`, `FS! ` | — | no existen |

- El desbloqueo es directo, como en el M5: escribir `1` en `F0md` y el objetivo en `F0Tg`.
- Desde parado, el ventilador tarda unos 3–4 s en arrancar y unos 8 s en llegar a 5.750 RPM.
- En modo automático macOS lo deja a 0 RPM. En manual, Brisa no baja de `F0Mn` (2.000 RPM).
- Reposo: el daemon recibe los avisos de dormir y despertar (probado en modo Sistema). Falta probar que suelta
  y recupera el ventilador cuando lo tiene en manual.
- En macOS 27, `AppleSmartBattery` guarda las capacidades (`DesignCapacity`, `AppleRawMaxCapacity`…)
  dentro de `BatteryData` y ya no publica `Temperature`; la temperatura sale de las claves `TB*` del SMC.

## Mac nuevo: cómo ayudar

```bash
brisa debug fans          # claves de ventilador en bruto
brisa debug keys F        # todas las claves que empiezan por F
sudo brisa probe          # prueba real: sube al 60 %, mide y devuelve el control
```

Abre un issue con la salida y tu modelo (`sysctl hw.model`).
