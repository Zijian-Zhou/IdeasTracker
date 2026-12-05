# Reproducible build environment for the Flutter client: Android APK + Linux desktop.
# Building the image accepts the Android SDK licenses.

FROM ubuntu:24.04

ARG FLUTTER_VERSION=3.50.1
ARG ANDROID_PLATFORM=android-37
ARG ANDROID_BUILD_TOOLS=36.0.0

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    ANDROID_HOME=/opt/android-sdk \
    ANDROID_SDK_ROOT=/opt/android-sdk \
    FLUTTER_HOME=/opt/flutter \
    PUB_CACHE=/root/.pub-cache
ENV PATH=$FLUTTER_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git unzip xz-utils zip file \
      openjdk-21-jdk-headless \
      clang cmake ninja-build pkg-config \
      libgtk-3-dev libsecret-1-dev libnotify-dev liblzma-dev libstdc++-14-dev \
    && rm -rf /var/lib/apt/lists/*

# Android command-line tools + SDK
RUN set -eux; \
    url=$(curl -fsSL https://dl.google.com/android/repository/repository2-3.xml \
          | grep -o 'commandlinetools-linux-[0-9]*_latest.zip' | sort -V | tail -1); \
    mkdir -p $ANDROID_HOME/cmdline-tools; \
    curl -fsSL -o /tmp/clt.zip "https://dl.google.com/android/repository/$url"; \
    unzip -q /tmp/clt.zip -d $ANDROID_HOME/cmdline-tools; \
    mv $ANDROID_HOME/cmdline-tools/cmdline-tools $ANDROID_HOME/cmdline-tools/latest; \
    rm /tmp/clt.zip; \
    yes | sdkmanager --licenses >/dev/null; \
    sdkmanager "platform-tools" "platforms;${ANDROID_PLATFORM}" "build-tools;${ANDROID_BUILD_TOOLS}" >/dev/null

# Flutter SDK pinned to the same version as the local toolchain
RUN git clone --depth 1 --branch ${FLUTTER_VERSION} https://github.com/flutter/flutter.git $FLUTTER_HOME \
    && git config --global --add safe.directory $FLUTTER_HOME \
    && flutter config --no-analytics --enable-linux-desktop --android-sdk $ANDROID_HOME \
    && flutter precache --android --linux \
    && yes | flutter doctor --android-licenses >/dev/null \
    && flutter --version

WORKDIR /work
COPY build.sh /usr/local/bin/build.sh
RUN sed -i 's/\r$//' /usr/local/bin/build.sh && chmod +x /usr/local/bin/build.sh
ENTRYPOINT ["/usr/local/bin/build.sh"]
