#pragma once
#include <QString>

// RONINHUB_TIMING=1: "roninhub-timing <ms since start> <event>" lines on stderr, to see where
// the time goes from opening the window to the apps on screen. Off otherwise.
void timingStart();
void timingMark(const QString &event);
