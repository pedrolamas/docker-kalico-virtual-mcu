# syntax = docker/dockerfile:1.6

## tools

ARG KLIPPER_REPOSITORY=https://github.com/KalicoCrew/kalico
ARG MOONRAKER_REPOSITORY=https://github.com/Arksine/moonraker
ARG KLIPPER_SHA
ARG MOONRAKER_SHA
ARG MJPG_STREAMER_SHA
ARG KLIPPER_VIRTUAL_PINS_SHA
ARG KIAUH_SHA
ARG MOONRAKER_TIMELAPSE_SHA

FROM debian:trixie AS tools

RUN <<eot
  set -e
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends --no-install-suggests \
    cmake \
    g++ \
    git \
    libcurl4-openssl-dev \
    libffi-dev \
    libldap2-dev \
    libsasl2-dev \
    libssl-dev \
    make \
    python3 \
    python3-dev \
    python3-setuptools \
    python3-virtualenv
  rm -rf /var/lib/apt/lists/*
eot

WORKDIR /build


## klipper

FROM tools AS klipper_source

ARG KLIPPER_REPOSITORY
ARG KLIPPER_SHA

RUN <<eot
  set -e
  git clone --filter=blob:none $KLIPPER_REPOSITORY klipper
  (
    cd klipper
    [ -n "$KLIPPER_SHA" ] && git reset --hard $KLIPPER_SHA || true
  )
eot

FROM klipper_source AS build_klipper_virtual

COPY klipper/virtual-mcu ./virtual-mcu
COPY klipper/virtual.config ./klipper/.config

RUN <<eot
  set -e
  sh ./virtual-mcu/install.sh ./klipper
  (
    cd klipper
    make olddefconfig
    make
  )
eot

FROM klipper_source AS build_klipper_host

COPY klipper/host.config ./klipper/.config

RUN <<eot
  set -e
  (
    cd klipper
    make
  )
eot

FROM klipper_source AS build_klipper

RUN <<eot
  set -e
  (
    cd klipper
    rm -rf .git lib out src
  )
  virtualenv klippy-env
  ./klippy-env/bin/pip install --no-compile --no-cache-dir -r klipper/scripts/klippy-requirements.txt
  # The image runs on other CPUs than the build host, so build chelper
  # without Kalico's -march=native (as in Kalico's own scripts/Dockerfile)
  ./klippy-env/bin/python -c "import sys; sys.path.insert(0, 'klipper/klippy'); import chelper; chelper.check_gcc_option = lambda o: False; chelper.get_ffi()"
eot


## moonraker

FROM tools AS build_moonraker

ARG MOONRAKER_REPOSITORY
ARG MOONRAKER_SHA

RUN <<eot
  set -e
  git clone --filter=blob:none $MOONRAKER_REPOSITORY moonraker
  (
    cd moonraker
    [ -n "$MOONRAKER_SHA" ] && git reset --hard $MOONRAKER_SHA || true
  )
eot

RUN <<eot
  set -e
  (
    cd moonraker
    rm -rf .git
  )
  virtualenv moonraker-env
  ./moonraker-env/bin/pip install --no-compile --no-cache-dir -r moonraker/scripts/moonraker-requirements.txt
eot


## mjpg-streamer

FROM tools AS build_mjpg_streamer

ARG MJPG_STREAMER_SHA

RUN : "${MJPG_STREAMER_SHA}" && git clone --depth 1 https://github.com/jacksonliam/mjpg-streamer

RUN <<eot
  set -e
  (
    cd mjpg-streamer
    (
      cd mjpg-streamer-experimental
      mkdir _build
      (
        cd _build
        cmake -DPLUGIN_INPUT_HTTP=OFF -DPLUGIN_INPUT_UVC=OFF -DPLUGIN_OUTPUT_FILE=OFF -DPLUGIN_OUTPUT_RTSP=OFF -DPLUGIN_OUTPUT_UDP=OFF ..
      )
      make
      rm -rf _build
    )
  )
eot

COPY mjpg_streamer_images ./mjpg-streamer/mjpg-streamer-experimental/images/


## other components

FROM tools AS others_source

ARG KLIPPER_VIRTUAL_PINS_SHA
ARG KIAUH_SHA
ARG MOONRAKER_TIMELAPSE_SHA

RUN <<eot
  set -e
  : "${KLIPPER_VIRTUAL_PINS_SHA}" "${KIAUH_SHA}" "${MOONRAKER_TIMELAPSE_SHA}"
  git clone --depth 1 https://github.com/pedrolamas/klipper-virtual-pins
  git clone --depth 1 https://github.com/th33xitus/kiauh
  git clone --depth 1 https://github.com/mainsail-crew/moonraker-timelapse
eot


## prepare rootfs

FROM tools AS rootfs

COPY rootfs .

COPY --from=build_klipper_host /build/klipper/out/klipper.elf ./usr/local/bin/klipper_mcu
COPY --from=build_klipper_virtual /build/klipper/out/klipper.elf ./usr/local/bin/klipper_virtual_mcu

RUN <<eot
  set -e
  chmod +x ./usr/local/bin/*
  chmod +x ./docker-entrypoint.sh
eot

WORKDIR /build/printer

COPY klipper_config ./printer_data/config/

COPY --from=build_klipper /build/klipper ./klipper/
COPY --from=build_klipper /build/klippy-env ./klippy-env/

COPY --from=build_moonraker /build/moonraker ./moonraker/
COPY --from=build_moonraker /build/moonraker-env ./moonraker-env/

COPY --from=build_mjpg_streamer /build/mjpg-streamer/mjpg-streamer-experimental ./mjpg-streamer/

COPY --from=others_source /build/klipper-virtual-pins/virtual_pins.py ./klipper/klippy/extras/virtual_pins.py
COPY --from=others_source /build/kiauh/kiauh/extensions/gcode_shell_cmd/assets/shell_command.cfg ./printer_data/config/printer/shell_command.cfg
COPY --from=others_source /build/moonraker-timelapse/component/timelapse.py ./moonraker/moonraker/components/timelapse.py
COPY --from=others_source /build/moonraker-timelapse/klipper_macro/timelapse.cfg ./printer_data/config/printer/timelapse.cfg

RUN <<eot
  set -e
  (
    cd printer_data
    mkdir comms
    mkdir database
    mkdir gcodes
    mkdir logs
  )
  virtualenv klippy-env
  virtualenv moonraker-env
  chown -R 1000:1000 .
eot


## final

FROM debian:trixie-slim AS final

ARG KLIPPER_REPOSITORY
ARG MOONRAKER_REPOSITORY
ARG KLIPPER_SHA
ARG MOONRAKER_SHA

ENV KLIPPER_REPOSITORY=$KLIPPER_REPOSITORY
ENV MOONRAKER_REPOSITORY=$MOONRAKER_REPOSITORY
ENV KLIPPER_SHA=$KLIPPER_SHA
ENV MOONRAKER_SHA=$MOONRAKER_SHA

WORKDIR /printer

RUN <<eot
  set -e
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends --no-install-suggests \
    ca-certificates \
    curl \
    iproute2 \
    libjpeg-dev \
    liblmdb-dev \
    libopenjp2-7 \
    libsodium-dev \
    libssl-dev \
    sudo \
    supervisor \
    zlib1g-dev
  apt-get autoremove -y
  apt-get clean -y
  rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
  groupadd --force -g 1000 printer
  useradd -rm -d /printer -g 1000 -u 1000 printer
  echo 'printer ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/printer
eot

COPY --from=rootfs /build /

USER printer

EXPOSE 7125 8080

ENTRYPOINT ["/docker-entrypoint.sh"]

CMD ["/usr/bin/supervisord", "-n"]
