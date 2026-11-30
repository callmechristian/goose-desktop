#include "AsciiNativeGrid.h"

#include <QQmlExtensionPlugin>
#include <qqml.h>

class GooseAsciiPlugin final : public QQmlExtensionPlugin
{
    Q_OBJECT
    Q_PLUGIN_METADATA(IID "org.qt-project.Qt.QQmlExtensionInterface/1.0")

public:
    void registerTypes(const char *uri) override
    {
        Q_INIT_RESOURCE(ascii_shaders);
        qmlRegisterType<AsciiNativeGrid>(uri, 1, 0, "AsciiNativeGrid");
    }
};

#include "AsciiGridPlugin.moc"
