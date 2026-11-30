#include "SharedGifFrame.h"

#include <QQmlExtensionPlugin>
#include <qqml.h>

class GooseGifPlugin final : public QQmlExtensionPlugin
{
    Q_OBJECT
    Q_PLUGIN_METADATA(IID "org.qt-project.Qt.QQmlExtensionInterface/1.0")

public:
    void registerTypes(const char *uri) override
    {
        qmlRegisterType<SharedGifFrame>(uri, 1, 0, "SharedGifFrame");
    }
};

#include "SharedGifPlugin.moc"
