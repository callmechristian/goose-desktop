#include "AsciiNativeGrid.h"

#include <QElapsedTimer>
#include <QFont>
#include <QFontMetricsF>
#include <QHash>
#include <QImage>
#include <QPainter>
#include <QQuickWindow>
#include <QRegularExpression>
#include <QSGGeometryNode>
#include <QSGMaterial>
#include <QSGMaterialShader>
#include <QSGTexture>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <functional>
#include <vector>

// One glyph coverage + halo texture for a font size. Immutable once built; the
// GUI thread builds it and render threads only read it (shared_ptr copies are
// taken during the scene graph sync, while the GUI thread is blocked).
struct GlyphAtlas {
    QImage image;           // RGBA8888: red = coverage, green = halo
    int fontPx = 0;
    int tileWidth = 0;
    int tileHeight = 0;
};

namespace {

constexpr int AtlasColumns = 16;
constexpr int FirstGlyph = 32;
constexpr int LastGlyph = 126;
constexpr int MaxColumns = 340;
constexpr int MaxRows = 130;
constexpr int MaxCells = MaxColumns * MaxRows;
constexpr int MinFontPx = 8;
constexpr int MaxFontPx = 96;
constexpr ushort PaletteBase = 0xe000;

struct Vertex {
    float x, y;
    float u, v;
    float r, g, b, a;
    float glow;
};
static_assert(sizeof(Vertex) == 9 * sizeof(float), "vertex layout must match attributes()");

const QSGGeometry::AttributeSet &attributes()
{
    static const QSGGeometry::Attribute list[] = {
        QSGGeometry::Attribute::createWithAttributeType(0, 2, QSGGeometry::FloatType,
                                                        QSGGeometry::PositionAttribute),
        QSGGeometry::Attribute::createWithAttributeType(1, 2, QSGGeometry::FloatType,
                                                        QSGGeometry::TexCoordAttribute),
        QSGGeometry::Attribute::createWithAttributeType(2, 4, QSGGeometry::FloatType,
                                                        QSGGeometry::ColorAttribute),
        QSGGeometry::Attribute::create(3, 1, QSGGeometry::FloatType)
    };
    static const QSGGeometry::AttributeSet set = {4, sizeof(Vertex), list};
    return set;
}

class AtlasMaterial;

class AtlasShader final : public QSGMaterialShader {
public:
    AtlasShader()
    {
        setShaderFileName(VertexStage, QStringLiteral(":/goose/ascii/build/atlas.vert.qsb"));
        setShaderFileName(FragmentStage, QStringLiteral(":/goose/ascii/build/atlas.frag.qsb"));
    }

    bool updateUniformData(RenderState &state, QSGMaterial *, QSGMaterial *) override
    {
        QByteArray *buffer = state.uniformData();
        if (buffer->size() < 68)
            return false;
        bool changed = false;
        if (state.isMatrixDirty()) {
            const QMatrix4x4 matrix = state.combinedMatrix();
            std::memcpy(buffer->data(), matrix.constData(), 64);
            changed = true;
        }
        if (state.isOpacityDirty()) {
            const float opacity = state.opacity();
            std::memcpy(buffer->data() + 64, &opacity, 4);
            changed = true;
        }
        return changed;
    }

    void updateSampledImage(RenderState &, int binding, QSGTexture **texture,
                            QSGMaterial *newMaterial, QSGMaterial *) override;
};

class AtlasMaterial final : public QSGMaterial {
public:
    AtlasMaterial() { setFlag(QSGMaterial::Blending, true); }
    ~AtlasMaterial() override { delete m_texture; }
    AtlasMaterial(const AtlasMaterial &) = delete;
    AtlasMaterial &operator=(const AtlasMaterial &) = delete;

    QSGMaterialType *type() const override
    {
        static QSGMaterialType materialType;
        return &materialType;
    }
    QSGMaterialShader *createShader(QSGRendererInterface::RenderMode) const override
    {
        return new AtlasShader;
    }
    int compare(const QSGMaterial *other) const override
    {
        if (this == other)
            return 0;
        return std::less<const QSGMaterial *>()(this, other) ? -1 : 1;
    }

    QSGTexture *texture() const { return m_texture; }
    // Takes ownership. Runs on the render thread that owns the node.
    void setTexture(QSGTexture *texture)
    {
        if (texture == m_texture)
            return;
        delete m_texture;
        m_texture = texture;
    }

private:
    QSGTexture *m_texture = nullptr;
};

void AtlasShader::updateSampledImage(RenderState &state, int binding, QSGTexture **texture,
                                     QSGMaterial *newMaterial, QSGMaterial *)
{
    if (binding != 1)
        return;
    QSGTexture *atlas = static_cast<AtlasMaterial *>(newMaterial)->texture();
    *texture = atlas;
    if (atlas)
        atlas->commitTextureOperations(state.rhi(), state.resourceUpdateBatch());
}

struct AtlasNode final : QSGGeometryNode {
    AtlasNode()
    {
        auto *g = new QSGGeometry(attributes(), 0, 0, QSGGeometry::UnsignedIntType);
        g->setDrawingMode(QSGGeometry::DrawTriangles);
        g->setVertexDataPattern(QSGGeometry::DynamicPattern);
        g->setIndexDataPattern(QSGGeometry::DynamicPattern);
        setGeometry(g);
        setFlag(QSGNode::OwnsGeometry);
        setMaterial(new AtlasMaterial);
        setFlag(QSGNode::OwnsMaterial);
    }

    AtlasMaterial *atlasMaterial() const { return static_cast<AtlasMaterial *>(material()); }

    // The atlas whose texture the material holds; keeps its metrics alive.
    std::shared_ptr<const GlyphAtlas> atlas;
};

std::shared_ptr<const GlyphAtlas> buildAtlas(int fontPx)
{
    QFont font(QStringLiteral("DejaVu Sans Mono"));
    font.setStyleHint(QFont::TypeWriter);
    font.setPixelSize(fontPx);
    const QFontMetricsF metrics(font);

    auto atlas = std::make_shared<GlyphAtlas>();
    atlas->fontPx = fontPx;
    atlas->tileWidth = std::max(8, int(std::ceil(metrics.horizontalAdvance(QLatin1Char('W')))) + 6);
    atlas->tileHeight = std::max(8, int(std::ceil(metrics.height())) + 6);
    const int width = AtlasColumns * atlas->tileWidth;
    const int height = ((LastGlyph - FirstGlyph + AtlasColumns) / AtlasColumns) * atlas->tileHeight;

    QImage glyphs(width, height, QImage::Format_ARGB32_Premultiplied);
    glyphs.fill(Qt::transparent);
    {
        QPainter painter(&glyphs);
        painter.setRenderHint(QPainter::TextAntialiasing, true);
        painter.setFont(font);
        painter.setPen(Qt::white);
        for (int glyph = FirstGlyph; glyph <= LastGlyph; ++glyph) {
            const int index = glyph - FirstGlyph;
            const QRect tile((index % AtlasColumns) * atlas->tileWidth,
                             (index / AtlasColumns) * atlas->tileHeight,
                             atlas->tileWidth, atlas->tileHeight);
            painter.drawText(tile, Qt::AlignCenter, QString(QChar(glyph)));
        }
    }

    // Red carries exact glyph coverage; green carries a small blurred halo
    // (separable 1-4-6-4-1 kernel), so glow costs one texture sample per
    // fragment at animation time.
    const int weights[5] = {1, 4, 6, 4, 1};
    std::vector<int> coverage(size_t(width) * size_t(height));
    for (int y = 0; y < height; ++y) {
        const auto *line = reinterpret_cast<const QRgb *>(glyphs.constScanLine(y));
        for (int x = 0; x < width; ++x)
            coverage[size_t(y) * size_t(width) + size_t(x)] = qAlpha(line[x]);
    }
    std::vector<int> horizontal(coverage.size());
    for (int y = 0; y < height; ++y) {
        const int *line = coverage.data() + size_t(y) * size_t(width);
        for (int x = 0; x < width; ++x) {
            int sum = 0;
            for (int d = -2; d <= 2; ++d)
                sum += weights[d + 2] * line[std::clamp(x + d, 0, width - 1)];
            horizontal[size_t(y) * size_t(width) + size_t(x)] = sum;
        }
    }
    QImage image(width, height, QImage::Format_RGBA8888);
    for (int y = 0; y < height; ++y) {
        const int *core = coverage.data() + size_t(y) * size_t(width);
        uchar *destination = image.scanLine(y);
        for (int x = 0; x < width; ++x) {
            int sum = 0;
            for (int d = -2; d <= 2; ++d)
                sum += weights[d + 2] * horizontal[size_t(std::clamp(y + d, 0, height - 1)) * size_t(width) + size_t(x)];
            const int halo = std::max(core[x], sum / 256);
            destination[4 * x] = uchar(core[x]);
            destination[4 * x + 1] = uchar(std::min(255, halo));
            destination[4 * x + 2] = 0;
            destination[4 * x + 3] = 255;
        }
    }
    atlas->image = std::move(image);
    return atlas;
}

// GUI thread only. Every grid with the same font size shares one atlas image;
// each window still uploads its own texture.
std::shared_ptr<const GlyphAtlas> sharedAtlas(int fontPx)
{
    static auto *cache = new QHash<int, std::weak_ptr<const GlyphAtlas>>;   // never destroyed at exit
    std::shared_ptr<const GlyphAtlas> atlas = cache->value(fontPx).lock();
    if (!atlas) {
        atlas = buildAtlas(fontPx);
        cache->insert(fontPx, atlas);
    }
    return atlas;
}

inline int displacement(ushort code)
{
    if (code < PaletteBase || code > PaletteBase + 0xff)
        return 0;
    return int(code) - PaletteBase - 128;
}

AsciiNativeGrid::Rgba parseColor(const QVariant &entry)
{
    QColor color;
    if (entry.metaType().id() == QMetaType::QColor) {
        color = entry.value<QColor>();
    } else {
        const QString value = entry.toString().trimmed();
        color = QColor::fromString(value);
        if (!color.isValid()) {
            // QColor accepts named and hexadecimal colors, but the JS scene
            // engine emits CSS rgb(r,g,b) strings, which QColor does not parse.
            static const QRegularExpression cssRgb(
                QStringLiteral(R"(^rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})(?:\s*,\s*(0|1|0?\.\d+|1\.0+))?\s*\)$)"),
                QRegularExpression::CaseInsensitiveOption);
            const QRegularExpressionMatch match = cssRgb.match(value);
            if (match.hasMatch()) {
                const int red = match.captured(1).toInt();
                const int green = match.captured(2).toInt();
                const int blue = match.captured(3).toInt();
                const qreal alpha = match.captured(4).isEmpty() ? 1.0 : match.captured(4).toDouble();
                if (red <= 255 && green <= 255 && blue <= 255)
                    color = QColor::fromRgbF(red / 255.0f, green / 255.0f, blue / 255.0f,
                                             float(std::clamp(alpha, qreal(0), qreal(1))));
            }
        }
    }
    if (!color.isValid())
        return {};
    return {color.redF(), color.greenF(), color.blueF(), color.alphaF()};
}

} // namespace

AsciiNativeGrid::AsciiNativeGrid(QQuickItem *parent) : QQuickItem(parent)
{
    setFlag(ItemHasContents, true);
}

// QML has assigned the initial properties: draw (or share) the atlas for the
// item's own font size. Until then updatePaintNode() draws nothing.
void AsciiNativeGrid::componentComplete()
{
    QQuickItem::componentComplete();
    refreshAtlas();
    update();
}

AsciiNativeGrid::~AsciiNativeGrid() = default;

void AsciiNativeGrid::refreshAtlas()
{
    const int font = std::clamp(int(std::lround(m_fontPx)), MinFontPx, MaxFontPx);
    if (!m_atlas || m_atlas->fontPx != font)
        m_atlas = sharedAtlas(font);
}

void AsciiNativeGrid::setColumns(int value)
{
    value = std::clamp(value, 0, MaxColumns);
    if (m_columns == value) return;
    m_columns = value;
    emit columnsChanged();
    update();
}

void AsciiNativeGrid::setRows(int value)
{
    value = std::clamp(value, 0, MaxRows);
    if (m_rows == value) return;
    m_rows = value;
    emit rowsChanged();
    update();
}

void AsciiNativeGrid::setFontPx(qreal value)
{
    if (!std::isfinite(value)) value = 20;
    value = std::clamp(value, qreal(MinFontPx), qreal(MaxFontPx));
    if (qFuzzyCompare(m_fontPx, value)) return;
    m_fontPx = value;
    if (isComponentComplete())
        refreshAtlas();
    emit fontPxChanged();
    update();
}

void AsciiNativeGrid::setGlow(qreal value)
{
    if (!std::isfinite(value)) value = 0;
    value = std::clamp(value, qreal(0), qreal(1));
    if (qFuzzyCompare(m_glow + 1, value + 1)) return;
    m_glow = value;
    emit glowChanged();
    update();
}

void AsciiNativeGrid::setFrame(const QString &value)
{
    if (m_frame == value) return;
    m_frame = value;
    emit frameChanged();
    update();
}

void AsciiNativeGrid::setOffsets(const QString &value)
{
    if (m_offsets == value) return;
    m_offsets = value;
    emit offsetsChanged();
    update();
}

void AsciiNativeGrid::setColors(const QVariantList &value)
{
    if (m_palette == value) return;
    m_palette = value;
    m_paletteSize = int(std::min<qsizetype>(256, m_palette.size()));
    m_colors.fill(Rgba{});
    for (int i = 0; i < m_paletteSize; ++i)
        m_colors[size_t(i)] = parseColor(m_palette.at(i));
    emit colorsChanged();
    emit paletteChanged();
    update();
}

QSGNode *AsciiNativeGrid::updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *)
{
    auto *node = static_cast<AtlasNode *>(oldNode);
    const int cellCount = m_columns * m_rows;
    QQuickWindow *view = window();
    if (!view || !m_atlas || m_atlas->image.isNull() || width() <= 0 || height() <= 0
            || cellCount <= 0 || cellCount > MaxCells || m_frame.size() < 2 * qsizetype(cellCount)) {
        delete node;
        return nullptr;
    }

    QElapsedTimer timer;
    timer.start();
    if (!node)
        node = new AtlasNode;
    if (node->atlas != m_atlas) {
        QSGTexture *texture = view->createTextureFromImage(m_atlas->image, QQuickWindow::TextureHasAlphaChannel);
        if (!texture) {
            delete node;
            return nullptr;
        }
        texture->setFiltering(QSGTexture::Linear);
        node->atlasMaterial()->setTexture(texture);
        node->atlas = m_atlas;
        node->markDirty(QSGNode::DirtyMaterial);
    }
    const GlyphAtlas &atlas = *node->atlas;
    const float atlasWidth = float(atlas.image.width());
    const float atlasHeight = float(atlas.image.height());

    const QChar *cells = m_frame.constData();
    auto drawable = [&](ushort glyph, ushort colorCode) {
        return glyph > FirstGlyph && glyph <= LastGlyph && colorCode >= PaletteBase
            && colorCode < PaletteBase + m_paletteSize && m_colors[colorCode - PaletteBase].a > 0;
    };
    int visibleCount = 0;
    for (int i = 0; i < cellCount; ++i)
        if (drawable(cells[2 * i].unicode(), cells[2 * i + 1].unicode()))
            ++visibleCount;

    QSGGeometry *geometry = node->geometry();
    geometry->allocate(visibleCount * 4, visibleCount * 6);
    auto *vertices = static_cast<Vertex *>(geometry->vertexData());
    quint32 *indices = geometry->indexDataAsUInt();
    const bool hasOffsets = m_offsets.size() >= 2 * qsizetype(cellCount);
    const QChar *offsetCodes = hasOffsets ? m_offsets.constData() : nullptr;
    const float cellWidth = float(width() / m_columns);
    const float cellHeight = float(height() / m_rows);
    const float quadWidth = float(atlas.tileWidth);
    const float quadHeight = float(atlas.tileHeight);
    const float glow = float(m_glow);
    int drawn = 0;
    for (int i = 0; i < cellCount && drawn < visibleCount; ++i) {
        const ushort glyph = cells[2 * i].unicode();
        const ushort colorCode = cells[2 * i + 1].unicode();
        if (!drawable(glyph, colorCode))
            continue;
        const Rgba &color = m_colors[colorCode - PaletteBase];
        const int glyphIndex = glyph - FirstGlyph;
        const int atlasColumn = glyphIndex % AtlasColumns;
        const int atlasRow = glyphIndex / AtlasColumns;
        const float u0 = float(atlasColumn * atlas.tileWidth) / atlasWidth;
        const float v0 = float(atlasRow * atlas.tileHeight) / atlasHeight;
        const float u1 = float((atlasColumn + 1) * atlas.tileWidth) / atlasWidth;
        const float v1 = float((atlasRow + 1) * atlas.tileHeight) / atlasHeight;
        const int column = i % m_columns;
        const int row = i / m_columns;
        const float dx = hasOffsets ? float(displacement(offsetCodes[2 * i].unicode())) : 0.0f;
        const float dy = hasOffsets ? float(displacement(offsetCodes[2 * i + 1].unicode())) : 0.0f;
        const float cx = (float(column) + 0.5f) * cellWidth + dx;
        const float cy = (float(row) + 0.5f) * cellHeight + dy;
        const float left = cx - quadWidth * 0.5f;
        const float top = cy - quadHeight * 0.5f;
        const float right = left + quadWidth;
        const float bottom = top + quadHeight;
        const float tone = float((colorCode - PaletteBase) % 32);
        const float halo = glow * std::clamp((tone - 18.0f) / 13.0f, 0.0f, 1.0f);
        Vertex *v = vertices + size_t(drawn) * 4;
        v[0] = {left, top, u0, v0, color.r, color.g, color.b, color.a, halo};
        v[1] = {right, top, u1, v0, color.r, color.g, color.b, color.a, halo};
        v[2] = {left, bottom, u0, v1, color.r, color.g, color.b, color.a, halo};
        v[3] = {right, bottom, u1, v1, color.r, color.g, color.b, color.a, halo};
        const quint32 base = quint32(drawn) * 4;
        quint32 *ix = indices + size_t(drawn) * 6;
        ix[0] = base; ix[1] = base + 2; ix[2] = base + 1;
        ix[3] = base + 2; ix[4] = base + 3; ix[5] = base + 1;
        ++drawn;
    }
    geometry->markVertexDataDirty();
    geometry->markIndexDataDirty();
    node->markDirty(QSGNode::DirtyGeometry);

    // Statistics are GUI-thread state: hand them over with a queued call whose
    // context is this item, so Qt drops it if the item is destroyed first.
    const qreal elapsedMs = qreal(timer.nsecsElapsed()) / 1000000.0;
    QMetaObject::invokeMethod(this, [this, elapsedMs, drawn] {
        ++m_builtFrames;
        m_lastBuildMs = elapsedMs;
        m_drawnCells = drawn;
        emit statsChanged();
    }, Qt::QueuedConnection);
    return node;
}
