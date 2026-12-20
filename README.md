# Brisa 🌬️

**Brisa** es un controlador de ventiladores y monitor térmico **open source (MIT)** para Macs con Apple Silicon.
Incluye curvas de temperatura, reglas de Auto Boost, alertas, diagnósticos y estado de la batería,
desde la barra de menús o desde la terminal.

> *English summary:* Brisa is a free, MIT-licensed fan control & thermal monitoring tool for Apple Silicon Macs
> (menu bar app + CLI + root daemon). Custom fan curves, auto-boost rules, emergency max, fan-failure detection,
> notifications, battery health, CSV logging. Written from scratch; see `CREDITS.md`.

## Funciones

| | |
|---|---|
| 🌡️ **Todos los sensores** | CPU (P/E cores), GPU, SoC, memoria, SSD, batería, flujo de aire, carcasa… Se descubren solos (SMC + HID), sin una tabla por modelo de chip. |
| 🌀 **Modos de ventilador** | Sistema (macOS), Máximo, Manual (% o RPM) y **Curva** temperatura → velocidad. |
| 📈 **Curvas editables** | Presets *Silencioso / Equilibrado / Rendimiento* y las tuyas, con gráfica en vivo, histéresis y rampas suaves para que no suban y bajen sin parar. |
| ⚡ **Auto Boost** | Reglas tipo «si la CPU llega a 88 °C, ventiladores al 100 % hasta que baje a 78 °C». Funcionan en cualquier modo, también en *Sistema*. |
| 🚨 **Emergencia** | Por encima de la temperatura crítica (100 °C por defecto) los ventiladores van al máximo, sea cual sea el modo. |
| 🔔 **Alertas** | Notificación si algo se calienta, si se activa la emergencia o si un ventilador parece averiado. |
| 🩺 **Diagnóstico** | Ventiladores que no giran, sensores, salud y ciclos de batería, presión térmica (throttling) y causas de apagados inesperados. |
| 🔋 **Batería** | Salud (% de la capacidad de diseño), ciclos, temperatura y estado. |
| 🧾 **Registro CSV** | `brisa log` guarda temperaturas y RPM para analizarlas. |
| 🖥️ **Panel** | Ventana «Abrir panel» con todo a la vista: temperaturas, gráficas de los últimos 10 min, ventiladores, control y todos los sensores. |
| 🪶 **Sin procesos externos** | Lee los sensores cada 2 s con llamadas directas al SMC; no lanza `powermetrics` ni otros programas. |
| 🛟 **Vuelta a macOS** | Las velocidades se limitan al rango que da el propio hardware. Al pasar a modo Sistema, detener el helper o dormir el Mac, el control vuelve a macOS; si el helper se cae, launchd lo reinicia y lo devuelve al arrancar. Cerrar la app no cambia nada: el helper mantiene el modo elegido. |

## Instalación

### Opción A: app ya compilada

1. Descarga `Brisa-x.y.z.zip` desde [Releases](../../releases) y mueve `Brisa.app` a *Aplicaciones*.
2. Como la app no está notarizada por Apple, la primera vez ejecuta:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Brisa.app
   ```
3. Abre Brisa → **Ajustes… → Helper → Instalar helper** (te pedirá la contraseña de administrador una vez).

### Opción B: desde el código

La app necesita Xcode: con el SDK de macOS 27, las Command Line Tools no traen los macros de SwiftUI.
Para la CLI y el daemon bastan las Command Line Tools.

```bash
git clone https://github.com/taras-olef/ventilacion-mac.git && cd ventilacion-mac
./scripts/build-app.sh                         # crea build/Brisa.app
sudo ./scripts/install-helper.sh build/Brisa.app/Contents/MacOS
open build/Brisa.app
```

Solo la CLI y el daemon:

```bash
make install        # swift build -c release + instala brisad (launchd) y /usr/local/bin/brisa
brisa status
```

## Uso desde la terminal

```bash
brisa                      # resumen: modo, temperaturas, ventiladores, batería
brisa sensors              # todos los sensores
brisa watch                # vista en vivo
brisa max                  # ventiladores al máximo
brisa set 60%              # velocidad fija (60 % del rango de cada ventilador)
brisa set 3500             # RPM fijas
brisa curve equilibrado    # seguir una curva
brisa curve-edit mia 50:0,65:30,80:70,90:100 --source cpu
brisa boost add "Render" --trigger 85 --release 75 --percent 100 --source cpu
brisa auto                 # devolver el control a macOS
brisa diag --shutdowns     # informe de diagnóstico
brisa log --interval 5 --out temps.csv
```

`--json` en `status`, `sensors`, `fans` y `battery` da la salida en JSON.

## Arquitectura

```
Brisa.app (SwiftUI, barra de menús) ─┐
                                     ├─ socket Unix /var/run/brisad.sock (JSON) ─→ brisad (root, launchd)
brisa (CLI) ─────────────────────────┘                                              │
                                                                                    ├─ AppleSMC (IOKit): ventiladores y temperaturas
                                                                                    ├─ HID: sensores de Apple Silicon
                                                                                    └─ bucle de control (curvas, Auto Boost, emergencia)
```

- `BrisaKit`: lógica pura y testeada (códecs del SMC, configuración, motor de control, protocolo).
- `BrisaHardware`: acceso a SMC, ventiladores, sensores, batería, sueño/reposo y sockets.
- `brisad`: daemon con privilegios; es el único que escribe en el SMC.
- `brisa` y `BrisaApp`: clientes.

Cualquier usuario puede leer el estado. Solo root o el usuario con la sesión iniciada pueden cambiar los ventiladores.
La configuración está en `/Library/Application Support/Brisa/config.json` y el log en `/var/log/brisad.log`.

Detalles del SMC en [`docs/HARDWARE.md`](docs/HARDWARE.md).

## Compatibilidad

- macOS 13 Ventura o posterior.
- **Probado en MacBook Pro M6** (`Mac18,1`, macOS 27.3): sensores, todos los modos, Auto Boost y emergencia.
  Pendiente: dormir y despertar el Mac con un modo distinto de *Sistema*.
- Apple Silicon M1 a M5 según la investigación pública. En chips posteriores al M6, Brisa detecta las claves en tiempo de ejecución; prueba con `sudo brisa probe` y, si algo falla, abre un issue con la salida de `brisa debug fans`.
- Intel: lectura completa; control básico mediante `F<n>Md` / `FS! `.
- Macs sin ventilador (MacBook Air): monitorización y batería.

## Desinstalar

```bash
sudo ./scripts/uninstall-helper.sh --purge
```

También desde Ajustes → Helper → Desinstalar.

## Aviso

Cambiar la velocidad de los ventiladores es responsabilidad tuya. Brisa no deja bajar de la velocidad mínima
que reporta el hardware, tiene un modo de emergencia y devuelve el control a macOS al detenerse o antes de dormir,
pero se ofrece **sin garantía** (ver `LICENSE`).
Brisa no está afiliada a Apple ni a ningún otro fabricante de software.

## Licencia

MIT. Créditos a los proyectos open source que documentaron el SMC en [`CREDITS.md`](CREDITS.md).
