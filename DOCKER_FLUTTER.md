# Docker Flutter workflow

All Flutter, Dart, Java, Gradle, and Android SDK tooling runs in Docker. Nothing
from that toolchain needs to be installed on Ubuntu.

The Compose service uses the pinned `linux/amd64` Cirrus Labs Flutter 3.22.1
image. The image's root-owned SDK runs as its intended user, while the
`flutter-docker` wrapper supplies the current Ubuntu UID and GID. A small
container entrypoint restores ownership of generated project and cache files
to that Ubuntu user after every command.

## First-time setup

Check that enough disk space is available before pulling the image:

```sh
df -h .
docker system df
```

Pull the pinned image:

```sh
docker compose pull flutter
```

Create only the Android platform in this directory:

```sh
./flutter-docker create --platforms=android --org com.example --project-name smart_bell_app .
```

Verify the containerized toolchain:

```sh
./flutter-docker --version
./flutter-docker doctor -v
```

Build the debug APK:

```sh
./flutter-docker build apk --debug
```

The APK will be written to
`build/app/outputs/flutter-apk/app-debug.apk`. Copy it to a real Android phone
and install it there; no emulator or Android Studio is required.

The first verified APK from this setup was preserved as
`artifacts/smart-bell-app-debug.apk`, after which `flutter clean` was run to
recover the large, regenerable build directory. The host had only about 3.3 GB
free after Docker released its temporary data, so freeing several more GB before
starting another full APK build is recommended.

## Useful commands

Run tests:

```sh
./flutter-docker test
```

Fetch dependencies after editing `pubspec.yaml`:

```sh
./flutter-docker pub get
```

Container caches are kept under `.docker-cache/` and are ignored by Git. This
also retains Android build-tools 30.0.3, which the pinned Flutter Gradle plugin
requires in addition to the Android SDK 34 tools already present in the image.
