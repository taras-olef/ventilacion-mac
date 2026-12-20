# Handoff: probar Brisa (ventilacion-mac) en el MacBook Pro M6

Este documento es para una sesión nueva de Claude Code que corre **en el MacBook Pro del usuario**
(Apple M6, 32 GB). La sesión anterior corría en la nube sin acceso a ningún Mac, así que escribió
y subió todo el código pero **no pudo probar el control real de ventiladores**. Tu trabajo es
probarlo en este Mac, arreglar lo que falle y subir los arreglos.

Responde al usuario en **español**.

---

## 1. Contexto

- **Repo:** https://github.com/taras-olef/ventilacion-mac (público, rama `main`).
  Sube los commits directamente a `main`, **sin pull request**; así lo pidió el usuario.
- **Qué es:** *Brisa*, un controlador de ventiladores y monitor térmico open source (MIT) para Apple Silicon,
  escrito desde cero. Las funciones se inspiran en lo que TG Pro anuncia públicamente; **no** se ha
  descompilado TG Pro ni se ha copiado código. El conocimiento del SMC viene de proyectos MIT
  (Stats, macfanctl, CurveFan), citados en `CREDITS.md`. No descompiles software de pago.
- **Partes:**
  - `Sources/BrisaKit`: lógica pura (códecs del SMC, config, motor de control, IPC). Tiene 35 tests.
  - `Sources/CBrisa`: shim en C con la estructura de 80 bytes del SMC y el lector de sensores HID.
  - `Sources/BrisaHardware`: SMC, `FanDriver` (desbloqueo del modo manual), sensores, batería,
    sueño/reposo y sockets.
  - `Sources/brisad`: daemon root (launchd), el único que escribe en el SMC. Socket `/var/run/brisad.sock`.
  - `Sources/brisa`: CLI.
  - `Sources/BrisaApp`: app SwiftUI de barra de menús, con la ventana «Abrir panel» (dashboard) y Ajustes.
- **Documentación técnica:** `docs/HARDWARE.md` (claves del SMC y secuencia de desbloqueo).

## 2. Estado actual

| Cosa | Estado |
|---|---|
| Compila en macOS (CI GitHub, macos-15) | ✅ |
| 35 tests unitarios | ✅ |
| Empaquetado `Brisa.app` + zip | ✅ (artefacto de la CI) |
| CLI lee el SMC (runner M1 virtual, sin ventiladores) | ✅ |
| **Control real de ventiladores en M6** | ❌ sin probar |
| Sensores de temperatura en M6 (SMC + HID) | ❌ sin probar |
| Instalación del helper (launchd), sueño/reposo y app real | ❌ sin probar |
| Consumo de CPU y energía | ❌ sin medir |

## 3. Riesgos conocidos en M6 (lo que más puede fallar)

1. **Clave de modo del ventilador.** El código prueba `F0md` (M5) y después `F0Md` (M1–M4). En M6
   puede llamarse distinto o no existir. La lógica está en `FanDriver.resolveStrategy()` / `ensureManual()`.
2. **Desbloqueo.** En M1–M4 hace falta `Ftst = 1` (si la escritura del modo devuelve `0x82`); en M5 no.
   En M6 puede hacer falta otra secuencia.
3. **Tipo de datos.** Se asume que `F<n>Tg` es `flt ` little-endian. Compruébalo con `brisa debug fans`.
4. **El firmware recupera el control.** El daemon reescribe el objetivo cada 10 s. Comprueba que basta.
5. **Sensores.** Los prefijos de las claves SMC (`Tp`, `Tg`…) o los nombres HID pueden cambiar en M6;
   lo que no se reconoce cae en el grupo «Otros».
6. **Helper sin firmar.** Va firmado ad-hoc. Comprueba que launchd lo arranca sin quejarse
   (Gatekeeper / `xattr`).

## 4. Pasos

### 4.1 Preparación
```bash
xcode-select -p || xcode-select --install       # hace falta Swift (Xcode o Command Line Tools)
git clone https://github.com/taras-olef/ventilacion-mac.git && cd ventilacion-mac
sysctl -n machdep.cpu.brand_string hw.model; sw_vers
swift test                                      # deben pasar los 35
swift build -c release
```

### 4.2 Lectura (sin root, sin riesgo)
```bash
.build/release/brisa status
.build/release/brisa sensors         # ¿salen CPU/GPU/SSD/batería con valores razonables?
.build/release/brisa debug fans      # ¿qué claves existen: F0md / F0Md / Ftst? ¿tipos?
.build/release/brisa debug keys F    # todas las claves que empiezan por F
.build/release/brisa battery
```
Guarda la salida de `debug fans`: es el dato clave para el M6.

### 4.3 Prueba de control sin daemon (root, se revierte sola)
Pide al usuario que escriba su contraseña de sudo cuando la pida. No guardes la contraseña.
```bash
sudo .build/release/brisa probe
```
Pone los ventiladores al 60 % durante 8 s, imprime las RPM cada segundo y devuelve el control a macOS.
- ✅ Si las RPM suben hacia el objetivo, el desbloqueo funciona. Anota el `Unlock method`.
- ❌ Si no responden o hay error, ve al apartado 5.

### 4.4 Helper + CLI
```bash
./scripts/build-app.sh
sudo ./scripts/install-helper.sh build/Brisa.app/Contents/MacOS
brisa status                       # Daemon: running
tail -n 50 /var/log/brisad.log
```
Prueba cada modo esperando unos 10 s entre uno y otro, y mira que las RPM cambien con `brisa fans`:
```bash
brisa max
brisa set 40%
brisa set 3000
brisa curve equilibrado
brisa boost add "Prueba" --trigger 50 --release 45 --percent 80 --source cpu   # se dispara enseguida
brisa boost remove prueba
brisa auto                         # las RPM deben volver a lo que decida macOS
```

### 4.5 Seguridad (obligatorio)
- **Parar el daemon devuelve el control:** `brisa max`, luego `sudo launchctl kickstart -k system/io.brisa.daemon`.
  Tras el reinicio el modo se vuelve a aplicar y no se queda nada en manual a medias. Revisa el log.
- **Sueño/reposo:** con `brisa max`, ejecuta `pmset sleepnow`, despierta el Mac y comprueba en el log
  `sleeping: fans returned to macOS` y luego `woke up: re-applying`.
- **Emergencia:** `brisa critical 60`, carga la CPU (`yes > /dev/null &` ×8 unos segundos) y comprueba que
  pasa a máximo. Después `killall yes` y **vuelve a poner** `brisa critical 100`.
- **Detección de fallos:** opcional. Solo hay que mirar que `fanAlerts` salga vacío en `brisa status --json`.

### 4.6 App y panel
```bash
xattr -dr com.apple.quarantine build/Brisa.app; open build/Brisa.app
```
Comprueba: el icono y la temperatura en la barra de menús, que el popover cambia de modo, que
«Abrir panel» muestra tarjetas, gráficas, anillos de ventilador y sensores, que en Ajustes se edita y guarda
una curva, y que salta la notificación de prueba. Haz capturas si puedes y descríbeselas al usuario.

### 4.7 Rendimiento (el usuario pidió «sin perder rendimiento»)
```bash
top -l 10 -s 2 -stats pid,command,cpu,mem | grep -Ei "brisad|Brisa"
```
El objetivo es una media muy por debajo del 1 % de CPU para `brisad` y la app. Si no, revisa el
coste de `HIDTemperatures.read()` y de `SensorReader.read()` (las lecturas del SMC son por clave).
Ideas: leer el HID cada 2–3 ciclos y limitar el panel a refrescar solo cuando está visible.

### 4.8 Limpieza al terminar
Deja el Mac como lo quiera el usuario. Si no dice nada: `brisa auto`, y pregúntale si quiere dejar
el helper instalado o quitarlo (`sudo ./scripts/uninstall-helper.sh`).

## 5. Si el control falla en M6

1. Compara la salida de `brisa debug fans` y `brisa debug keys F` con la tabla de `docs/HARDWARE.md`.
2. Busca la clave de modo real (algo con valor 0 o 3 que cambie al usar otra app de ventiladores, si el
   usuario tiene una instalada; no la descompiles, solo observa las claves del SMC antes y después).
3. Ajusta `FanDriver.resolveStrategy()` / `ensureManual()` en `Sources/BrisaHardware/FanDriver.swift`.
   Mantén el soporte de M1–M5.
4. Si el SMC devuelve un código nuevo, añade el caso en `SMCError` y documenta la secuencia en `docs/HARDWARE.md`.
5. Vuelve a ejecutar `swift test`, el paso 4.3 y el apartado 4.5 completo.

## 6. Al acabar

- Commits pequeños y claros, `git push origin main`, sin PR. Comprueba que la CI
  (`.github/workflows/ci.yml`) termina en verde.
- Actualiza `README.md` (sección Compatibilidad: «Probado en MacBook Pro M6») y `docs/HARDWARE.md` con
  lo que hayas aprendido del M6.
- Si todo va bien, ofrece al usuario publicar `v0.1.0`: `git tag v0.1.0 && git push origin v0.1.0`
  lanza `release.yml`, que crea la release con el zip.
- Resume para el usuario, en español, qué funciona, qué has cambiado y qué queda pendiente.
- Para cualquier texto pensado para personas (README, docs), el usuario quiere que pases la skill
  `/unslop` (theclaymethod/unslop). Sus escáneres solo funcionan en inglés, así que con texto en español
  aplica su contrato a mano: tocar solo los defectos confirmados y no inventar afirmaciones.
