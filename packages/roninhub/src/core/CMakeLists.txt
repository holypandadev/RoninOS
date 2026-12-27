find_package(AppStreamQt 1.0 REQUIRED)
find_package(PkgConfig REQUIRED)
pkg_check_modules(FLATPAK REQUIRED IMPORTED_TARGET flatpak)
pkg_check_modules(APPSTREAM REQUIRED IMPORTED_TARGET appstream)

add_library(roninhub-core STATIC
    timing.h timing.cpp version.cpp appentry.cpp vendorapps.h vendorapps.cpp packagesize.h packagesize.cpp catalog.cpp categories.cpp sources.cpp dpkgstatus.cpp
    job.h job.cpp flatpakbackend.cpp flatpakadapter.h backends.h upgradeinfo.h
    helperclient.h helperclient.cpp applistmodel.h applistmodel.cpp hub.h hub.cpp
    disks.h disks.cpp appsdisks.h appsdisks.cpp disklist.h disklist.cpp defaultloader.cpp localfile.h localfile.cpp storetext.h storetext.cpp firmware.h firmware.cpp appimageupdate.cpp aptsources.h aptsources.cpp zsync.h zsync.cpp appimages.h appimages.cpp localfiles.h localfiles.cpp boundedrun.h boundedrun.cpp gpu.h gpu.cpp
    systeminfo.h systeminfo.cpp
    commands.h commands.cpp desktopsettings.h desktopsettings.cpp filewatch.h filewatch.cpp
    addons.h addons.cpp pluginneeds.h pluginneeds.cpp extrapackages.h extrapackages.cpp pluginplaces.h pluginplaces.cpp extras.h extras.cpp
    desktopentries.h desktopentries.cpp pcsettings.h pcsettings.cpp jsonfile.h jsonfile.cpp notifier.h notifier.cpp imagenetwork.h imagenetwork.cpp)
target_include_directories(roninhub-core PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_definitions(roninhub-core PUBLIC RONINHUB_VERSION="${RONINHUB_VERSION}")
target_link_libraries(roninhub-core PUBLIC Qt6::Core Qt6::Concurrent Qt6::DBus Qt6::Network AppStreamQt PRIVATE PkgConfig::FLATPAK PkgConfig::APPSTREAM)
