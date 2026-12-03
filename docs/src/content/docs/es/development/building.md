---
title: Compilar binarios
description: Empaqueta el script y compila los binarios autónomos.
---

## Estructura del proyecto

```text
src/            módulos del programa
├── main.sh          punto de entrada y orquestación
├── cloudflare.sh    interacción con la API de Cloudflare
├── config.sh        parseo de la configuración YAML
├── ip.sh            detección de IP (interfaz local + servicios externos)
├── network.sh       wrapper HTTP sobre curl, GNU Wget o PowerShell
├── logger.sh        logging a consola y fichero, redacción de secretos
└── notifications.sh Telegram / Discord

tools/          herramientas de build y calidad
tests/          tests unitarios con bashunit
cloudflare-dns-updater.sh   lanzador de desarrollo (ejecuta desde el código fuente)
```

## Monolito

Todos los módulos de `src/` fusionados en un único script autocontenido:

```bash
./tools/bundle.sh
# → dist/cloudflare-dns-updater-monolith.sh
```

## Binarios autónomos

`tools/build-all.sh` genera los binarios de Linux y macOS: descarga builds estáticos de bash y jq para la arquitectura objetivo, verifica cada uno contra un SHA-256 registrado, los empaqueta con el monolito y compila `tools/launcher.c` como ejecutor autoextraíble. No hay objetivo Windows, porque el programa necesita un Bash real y no existe ninguno empaquetable en un solo fichero.

```bash
# --all compila los objetivos Linux (x86_64 + aarch64)
./tools/build-all.sh --all

# El resto de plataformas se compilan nombrándolas explícitamente
./tools/build-all.sh macos aarch64
```

Requiere GCC en Linux, y además `aarch64-linux-gnu-gcc` para compilar el binario aarch64 en un host x86_64. En macOS requiere `cc`, de las Xcode Command Line Tools. Los lanzadores de Linux se enlazan en estático, así que arrancan en sistemas antiguos y en Alpine. Los artefactos quedan en `dist/`.

Para comprobar que un binario funciona, pásalo por la prueba de humo. Responde ella misma en lugar de Cloudflare, así que no necesita cuenta ni cambia nada:

```bash
./tools/smoke-test.sh dist/cf-updater-linux-x86_64
```

Una descarga que falle, llegue truncada, no sea un ejecutable o no coincida con su digest registrado aborta la compilación. Actualizar una herramienta empaquetada implica cambiar tanto la versión fijada como su SHA-256 en `expected_sha256()`.

## Publicar una release

Las releases se controlan con el fichero `VERSION` de la raíz del repositorio:

1. Sube la versión en **ambos** sitios: el fichero `VERSION` y la constante `VERSION` de `src/main.sh` (un test unitario falla si difieren).
2. Mergea a `main`.

El workflow **Build & Release Binaries** compila los cuatro binarios (Linux y macOS, cada uno para x86_64 y aarch64), ejecuta cada uno en su propio sistema con `tools/smoke-test.sh` y ejecuta el programa desde el código fuente en Windows, macOS y Linux. Solo si todo eso pasa crea el tag `vX.Y.Z` y publica la release de GitHub con notas autogeneradas. Los pull requests que tocan el programa o las herramientas de compilación hacen todo menos la release, igual que ejecutar el workflow manualmente (`workflow_dispatch`).
