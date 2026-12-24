#!/bin/bash
# Install hardware-only drivers: RealSense, YDLidar SDK, and Jetson.GPIO.
# Only runs when REAL=1.

set -e

# The Jazzy camera wrapper depends on the matching librealsense SDK.
apt-get install -y --no-install-recommends ros-jazzy-realsense2-camera

# Jetson GPIO (pip; apt package only in NVIDIA repos)
/opt/mushr-python/bin/python -m pip install --no-cache-dir Jetson.GPIO

# YDLidar SDK (system-wide install so find_package(ydlidar_sdk) works)
git clone https://github.com/YDLIDAR/YDLidar-SDK.git /tmp/ydlidar-sdk
cd /tmp/ydlidar-sdk
mkdir build && cd build
cmake .. && make -j"$(nproc)" && make install
ldconfig
cd /
rm -rf /tmp/ydlidar-sdk
