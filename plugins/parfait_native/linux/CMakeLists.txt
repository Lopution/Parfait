cmake_minimum_required(VERSION 3.10)

set(PROJECT_NAME "parfait_native")
project(${PROJECT_NAME} LANGUAGES CXX)

include("../cargokit/cmake/cargokit.cmake")
apply_cargokit(${PROJECT_NAME} ../../../rust/crates/parfait-ffi parfait_native "")

set(parfait_native_bundled_libraries
  "${${PROJECT_NAME}_cargokit_lib}"
  PARENT_SCOPE
)
