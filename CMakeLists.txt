cmake_minimum_required(VERSION 3.20)
project(TroiaLens VERSION 1.0.0 LANGUAGES CXX OBJCXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0")
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64")

set(NPP_MACOS_DIR "${CMAKE_SOURCE_DIR}/../../notepad-plus-plus-macos")
set(SCINTILLA_INCLUDE "${NPP_MACOS_DIR}/scintilla/include")
set(NPP_PLUGIN_INCLUDE "${NPP_MACOS_DIR}/src")

add_library(TroiaLens SHARED
    src/TroiaLens.mm
    src/Syntax.mm
    src/Settings.mm
    src/PanelController.mm
    src/HttpServer.mm
    src/ShortcutsWindow.mm
)
target_include_directories(TroiaLens PRIVATE
    ${NPP_PLUGIN_INCLUDE}
    ${SCINTILLA_INCLUDE}
    src)
target_link_libraries(TroiaLens PRIVATE
    "-framework Cocoa"
    "-framework WebKit")
target_compile_options(TroiaLens PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
set_target_properties(TroiaLens PROPERTIES PREFIX "" SUFFIX ".dylib")
# Stamp version into the dylib Mach-O current_version (Plugins Admin reads it).
target_link_options(TroiaLens PRIVATE "-Wl,-current_version,${PROJECT_VERSION}")

set(PLUGIN_INSTALL_DIR "$ENV{HOME}/Library/Application Support/Nextpad++/plugins/TroiaLens")
install(TARGETS TroiaLens DESTINATION "${PLUGIN_INSTALL_DIR}")
# The analysis UI (upstream React app, built — see resources/web/VENDORED.md);
# the plugin serves it from <plugin dir>/web like the Windows build.
install(DIRECTORY "${CMAKE_SOURCE_DIR}/resources/web/" DESTINATION "${PLUGIN_INSTALL_DIR}/web")

# Offline tests (host arch only, not part of the plugin)
add_executable(syntax_test EXCLUDE_FROM_ALL
    test/syntax_test.mm
    src/Syntax.mm)
target_include_directories(syntax_test PRIVATE src)
target_link_libraries(syntax_test PRIVATE "-framework Foundation")
target_compile_options(syntax_test PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)

add_executable(ranges_test EXCLUDE_FROM_ALL
    test/ranges_test.mm)
target_include_directories(ranges_test PRIVATE src)
target_link_libraries(ranges_test PRIVATE "-framework Foundation")
target_compile_options(ranges_test PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)

add_executable(http_test EXCLUDE_FROM_ALL
    test/http_test.mm
    src/HttpServer.mm)
target_include_directories(http_test PRIVATE src)
target_link_libraries(http_test PRIVATE "-framework Foundation")
target_compile_options(http_test PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
