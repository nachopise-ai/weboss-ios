# WeBoss para iPhone · 14.1.13

Código de la aplicación para iOS y del módulo compartido Kotlin Multiplatform, basado en [Metrolist](https://github.com/MetrolistGroup/Metrolist). Se distribuye bajo [GPLv3](LICENSE). Se conservan los avisos de terceros en los recursos compartidos.

## Compilar en macOS

Usa un Mac con Apple Silicon, Xcode 26, el SDK de iOS 26, un simulador de iPhone y Java para iniciar Gradle. El proyecto configura el daemon con JDK 25. Ejecuta desde la raíz del repositorio.

```sh
python3 scripts/check_compose_resource_escapes.py
bash scripts/build_ios.sh --sim --run
```

Para generar un paquete de dispositivo sin firmar, ejecuta `bash scripts/build_ios.sh --ipa`. El archivo se crea en `dist/Metrolist.ipa`. Para instalarlo necesitas tu propia firma de Apple. La app usa `com.nachopise.weboss`. Comprueba la disponibilidad del identificador en tu equipo de Apple antes de firmar. Para el widget registra también el sufijo `.widget` y el grupo `group.com.nachopise.weboss` para ambos destinos.

Para pruebas con firma personal puedes ejecutar `python3 scripts/prepare_personal_ipa.py dist/Metrolist.ipa dist/WeBoss-personal.ipa`. Esta copia omite el widget y su grupo, mantiene el ejecutable y sigue necesitando firma. Los esquemas de enlace heredados de Metrolist pueden abrir la app equivocada si ambas están instaladas. El cambio de identificador crea una instalación independiente y los datos anteriores no se migran automáticamente.

## Configuración de una copia independiente

- Las constantes `GOOGLE_API_KEY` y `REQUEST_KEY` en `PageBoundPoTokenMinter.kt` están vacías. Usa tu propia configuración autorizada. Sin ella puede fallar la reproducción que necesita ese proveedor.
- `WEB_CLIENT_ID` en `SpotifyUrlPlaylistImporter.kt` se deja vacío. La importación de listas que use ese cliente requiere configuración propia.
- El envío de diagnósticos necesita consentimiento y un valor propio de `CrashReportingDSN` en Info.plist. Por defecto está desactivado.
- No incluyas certificados, contraseñas ni claves de servidor en el cliente. Comunica problemas de seguridad mediante un aviso privado al responsable del repositorio, sin publicar datos personales.

Este repositorio es para iOS. Los archivos Gradle de otras plataformas permiten configurar el proyecto compartido. El código de Android se encuentra en [WeBoss para Android](https://github.com/nachopise-ai/weboss).

En equipos con poca memoria puedes añadir `iosLowMemoryLink=true` a `gradle.properties` para omitir la optimización final del módulo Kotlin/Native. La compilación de distribución sigue usando Release y puede ocupar más espacio.
