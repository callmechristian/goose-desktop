#pragma once

#include <QQuickItem>
#include <QVariantList>

#include <array>
#include <memory>

struct GlyphAtlas;

// A single scene-graph draw batch for a fixed ASCII grid. QML supplies one
// printable BMP glyph and one private-use palette code unit per cell.
//
// Threading: every property lives on the GUI thread. The colors are parsed and
// the glyph atlas is drawn there too (QVariant, QRegularExpression and QFont
// never run on a render thread). updatePaintNode() runs on the window's render
// thread while the GUI thread is blocked in the scene graph sync, so it may read
// the members below but never write them; the build statistics come back to
// the GUI thread through a queued call bound to this item's lifetime. The atlas
// for the item's font size is first drawn when QML has set its properties
// (componentComplete), not for the default size in the constructor.
class AsciiNativeGrid : public QQuickItem
{
    Q_OBJECT
    Q_PROPERTY(int columns READ columns WRITE setColumns NOTIFY columnsChanged)
    Q_PROPERTY(int rows READ rows WRITE setRows NOTIFY rowsChanged)
    Q_PROPERTY(qreal fontPx READ fontPx WRITE setFontPx NOTIFY fontPxChanged)
    Q_PROPERTY(qreal glow READ glow WRITE setGlow NOTIFY glowChanged)
    Q_PROPERTY(QString frame READ frame WRITE setFrame NOTIFY frameChanged)
    Q_PROPERTY(QString offsets READ offsets WRITE setOffsets NOTIFY offsetsChanged)
    Q_PROPERTY(QVariantList colors READ colors WRITE setColors NOTIFY colorsChanged)
    // Deprecated name of `colors`: it shadows Qt Quick's Item.palette (a virtual
    // property since Qt 6.10), which plain Qt runtimes warn about. Kept until
    // every AsciiScene.qml sets `colors`, then removed.
    Q_PROPERTY(QVariantList palette READ colors WRITE setColors NOTIFY paletteChanged)
    // Diagnostics share one signal: a binding that reads all three re-evaluates
    // once per built frame, not three times.
    Q_PROPERTY(qulonglong builtFrames READ builtFrames NOTIFY statsChanged)
    Q_PROPERTY(qreal lastBuildMs READ lastBuildMs NOTIFY statsChanged)
    Q_PROPERTY(int drawnCells READ drawnCells NOTIFY statsChanged)

public:
    explicit AsciiNativeGrid(QQuickItem *parent = nullptr);
    ~AsciiNativeGrid() override;

    int columns() const { return m_columns; }
    int rows() const { return m_rows; }
    qreal fontPx() const { return m_fontPx; }
    qreal glow() const { return m_glow; }
    QString frame() const { return m_frame; }
    QString offsets() const { return m_offsets; }
    QVariantList colors() const { return m_palette; }
    qulonglong builtFrames() const { return m_builtFrames; }
    qreal lastBuildMs() const { return m_lastBuildMs; }
    int drawnCells() const { return m_drawnCells; }

    void setColumns(int value);
    void setRows(int value);
    void setFontPx(qreal value);
    void setGlow(qreal value);
    void setFrame(const QString &value);
    void setOffsets(const QString &value);
    void setColors(const QVariantList &value);

    struct Rgba { float r = 0, g = 0, b = 0, a = 0; };

signals:
    void columnsChanged();
    void rowsChanged();
    void fontPxChanged();
    void glowChanged();
    void frameChanged();
    void offsetsChanged();
    void colorsChanged();
    void paletteChanged();
    void statsChanged();

protected:
    QSGNode *updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *) override;
    void componentComplete() override;

private:
    void refreshAtlas();

    int m_columns = 0;
    int m_rows = 0;
    qreal m_fontPx = 20;
    qreal m_glow = 0;
    QString m_frame;
    QString m_offsets;
    QVariantList m_palette;
    std::array<Rgba, 256> m_colors {};   // parsed palette; alpha 0 = not drawn
    int m_paletteSize = 0;
    std::shared_ptr<const GlyphAtlas> m_atlas;
    qulonglong m_builtFrames = 0;
    qreal m_lastBuildMs = 0;
    int m_drawnCells = 0;
};
