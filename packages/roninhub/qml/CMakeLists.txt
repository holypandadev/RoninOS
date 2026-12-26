set_source_files_properties(Theme.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)
qt_add_library(roninhub-ui STATIC register.cpp)
qt_add_qml_module(roninhub-ui
    URI RoninHub
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/RoninHub
    VERSION 1.0
    QML_FILES
        Main.qml Theme.qml Sidebar.qml Discover.qml AppPage.qml PackageTypeChoice.qml Library.qml Updates.qml FilePage.qml ScreenshotGallery.qml Hero.qml SearchPalette.qml ExtrasPage.qml
        components/Icon.qml components/Logo.qml components/Frame.qml components/DialogFrame.qml components/Corners.qml components/Marker.qml components/Segmented.qml
        components/Entrance.qml components/AppButton.qml components/PillButton.qml components/CopyLine.qml components/Chip.qml
        components/AppIcon.qml components/AppTile.qml components/ProgressPill.qml components/StopWaiting.qml components/SectionTitle.qml
        components/Header.qml components/TitleBar.qml components/ResizeEdges.qml
        DesktopPage.qml DriversPage.qml DisksPage.qml SettingsPage.qml
        AboutPage.qml
        components/Toggle.qml components/SelectBox.qml components/SettingsRow.qml components/LookCard.qml
        components/CheckMark.qml components/PlainToolTip.qml WelcomePage.qml
    RESOURCES
        components/logo-3d.png
        components/logo-3d-large.png
)
target_include_directories(roninhub-ui PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(roninhub-ui PUBLIC roninhub-core Qt6::Qml PRIVATE Qt6::Quick Qt6::QuickControls2)
