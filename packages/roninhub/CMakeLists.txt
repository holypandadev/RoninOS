cmake_minimum_required(VERSION 3.25)
project(roninhub LANGUAGES CXX)
# The package's version, from its changelog: what the window and --version say.
file(STRINGS debian/changelog RONINHUB_VERSION LIMIT_COUNT 1 REGEX "^roninhub \\(")
string(REGEX REPLACE "^roninhub \\(([^)]+)\\).*" "\\1" RONINHUB_VERSION "${RONINHUB_VERSION}")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS debian/changelog)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
include(GNUInstallDirs)

find_package(Qt6 6.8 REQUIRED COMPONENTS Core Concurrent Network Gui Qml Quick QuickControls2 DBus Test)
qt_standard_project_setup(REQUIRES 6.8)

add_subdirectory(src/core)
add_subdirectory(src/helper)
add_subdirectory(qml)
add_subdirectory(src)

enable_testing()
add_subdirectory(tests)

install(FILES data/org.roninos.Hub.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES data/org.roninos.Hub.metainfo.xml DESTINATION ${CMAKE_INSTALL_DATADIR}/metainfo)
install(FILES data/org.roninos.Hub.svg DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps)
install(FILES data/featured.json data/protected-packages data/removable-apps DESTINATION ${CMAKE_INSTALL_DATADIR}/roninhub)
install(DIRECTORY data/looks/ DESTINATION ${CMAKE_INSTALL_DATADIR}/roninhub/looks)
install(DIRECTORY data/themes/ DESTINATION ${CMAKE_INSTALL_DATADIR}/roninhub/themes)
install(FILES data/themes-NOTICE DESTINATION ${CMAKE_INSTALL_DOCDIR} RENAME NOTICE)
install(FILES data/apt/50roninhub-appstream DESTINATION ${CMAKE_INSTALL_SYSCONFDIR}/apt/apt.conf.d)
install(FILES data/dbus/org.roninos.Hub1.conf DESTINATION ${CMAKE_INSTALL_DATADIR}/dbus-1/system.d)
install(FILES data/dbus/org.roninos.Hub1.service DESTINATION ${CMAKE_INSTALL_DATADIR}/dbus-1/system-services)
install(FILES data/systemd/roninhub-helper.service data/systemd/roninhub-offline-update.service
              data/systemd/roninhub-boot-repair.service DESTINATION lib/systemd/system)
install(FILES data/systemd/user/roninhub-check.service data/systemd/user/roninhub-check.timer DESTINATION lib/systemd/user)
install(PROGRAMS data/libexec/roninhub-offline-update data/libexec/roninhub-boot-repair DESTINATION libexec)
install(FILES data/polkit/org.roninos.hub.policy DESTINATION ${CMAKE_INSTALL_DATADIR}/polkit-1/actions)
install(FILES data/polkit/50-roninhub.rules DESTINATION ${CMAKE_INSTALL_DATADIR}/polkit-1/rules.d)
