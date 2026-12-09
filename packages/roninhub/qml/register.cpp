#include "register.h"

#include <QQmlEngine>

#include "applistmodel.h"
#include "hub.h"

void registerHub(Hub *hub)
{
    qmlRegisterUncreatableType<AppListModel>("RoninHub.Core", 1, 0, "AppListModel", QStringLiteral("Comes from Hub"));
    qmlRegisterSingletonInstance("RoninHub.Core", 1, 0, "Hub", hub);
}
