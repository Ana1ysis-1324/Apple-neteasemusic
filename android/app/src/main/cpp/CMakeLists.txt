cmake_minimum_required(VERSION 3.22.1)
project(usb_audio C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)

# libusb 1.0.27（LGPL-2.1）随源码一起构建为共享库 libusb1_0.so，
# 满足 LGPL 对可替换动态库的要求；源码位于 third_party/libusb。
set(LIBUSB_ROOT ${CMAKE_CURRENT_SOURCE_DIR}/third_party/libusb)

add_library(usb1_0 SHARED
  ${LIBUSB_ROOT}/libusb/core.c
  ${LIBUSB_ROOT}/libusb/descriptor.c
  ${LIBUSB_ROOT}/libusb/hotplug.c
  ${LIBUSB_ROOT}/libusb/io.c
  ${LIBUSB_ROOT}/libusb/sync.c
  ${LIBUSB_ROOT}/libusb/strerror.c
  ${LIBUSB_ROOT}/libusb/os/linux_usbfs.c
  ${LIBUSB_ROOT}/libusb/os/events_posix.c
  ${LIBUSB_ROOT}/libusb/os/threads_posix.c
  ${LIBUSB_ROOT}/libusb/os/linux_netlink.c
)
target_include_directories(usb1_0 PRIVATE
  ${LIBUSB_ROOT}
  ${LIBUSB_ROOT}/libusb
  ${LIBUSB_ROOT}/libusb/os
)
target_compile_options(usb1_0 PRIVATE -fvisibility=hidden -pthread -O2)
target_link_libraries(usb1_0 PRIVATE log)

# USB Audio 独占输出驱动（UAC1/UAC2 Type I PCM，等时传输）+ JNI 桥接。
add_library(usb_audio SHARED
  uac_driver.cpp
  usb_audio_jni.cpp
)
target_include_directories(usb_audio PRIVATE
  ${LIBUSB_ROOT}/libusb
  ${CMAKE_CURRENT_SOURCE_DIR}
)
target_compile_options(usb_audio PRIVATE
  -Wall -Wextra -Wno-unused-parameter -fvisibility=hidden -pthread -O2
)
target_link_libraries(usb_audio PRIVATE usb1_0 log)
