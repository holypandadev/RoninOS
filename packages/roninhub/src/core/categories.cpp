#include "categories.h"

#include <QHash>

QStringList storeCategoriesFor(const QStringList &freedesktopCategories)
{
    // Store category -> freedesktop categories, in the order the store shows them.
    static const QList<QPair<QString, QStringList>> table = {
        {QStringLiteral("Games"), {QStringLiteral("Game")}},
        {QStringLiteral("Create & Design"), {QStringLiteral("Graphics")}},
        {QStringLiteral("Develop"), {QStringLiteral("Development")}},
        {QStringLiteral("Office & Study"), {QStringLiteral("Office"), QStringLiteral("Education"), QStringLiteral("Science")}},
        {QStringLiteral("Chat & Social"), {QStringLiteral("Chat"), QStringLiteral("InstantMessaging"), QStringLiteral("Email"), QStringLiteral("VideoConference")}},
        {QStringLiteral("Music & Video"), {QStringLiteral("AudioVideo"), QStringLiteral("Audio"), QStringLiteral("Video")}},
        {QStringLiteral("Utilities"), {QStringLiteral("Utility"), QStringLiteral("System"), QStringLiteral("FileTools")}},
    };
    QStringList out;
    for (const auto &[store, fdo] : table)
        for (const auto &c : freedesktopCategories)
            if (fdo.contains(c)) {
                out << store;
                break;
            }
    return out;
}
