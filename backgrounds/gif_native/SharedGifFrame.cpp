#include "SharedGifFrame.h"

#include <QElapsedTimer>
#include <QFileInfo>
#include <QImageReader>
#include <QPointer>
#include <QQuickWindow>
#include <QSGSimpleTextureNode>
#include <QSGTexture>
#include <QTimer>

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <vector>

namespace {

constexpr qint64 MaxGifBytes = 128LL * 1024 * 1024;
constexpr int MaxGifWidth = 960;
constexpr int MaxGifHeight = 540;
constexpr int MaxGifFrames = 238;
// Reading frames stops after about this much work on the GUI thread and
// continues from the event loop (a 960x540 frame takes 3-7 ms to decode).
constexpr qint64 ReadSliceNs = 12LL * 1000 * 1000;
// A paused scene showing one of its first frames gives its decoder up at once:
// reading back to that frame costs at most this many decodes.
constexpr int CheapFrames = 8;
constexpr int DefaultDecoderHoldMs = 30000;

// How long a paused scene keeps its decoder; GOOSE_GIF_DECODER_HOLD_MS for tests.
int decoderHoldMs()
{
    static const int value = [] {
        bool ok = false;
        const int ms = qEnvironmentVariableIntValue("GOOSE_GIF_DECODER_HOLD_MS", &ok);
        return ok && ms >= 0 ? ms : DefaultDecoderHoldMs;
    }();
    return value;
}

// GUI thread only. Weak references: an entry lives while a viewer holds it.
// Allocated once and never destroyed, so nothing runs during static teardown
// after the application object is gone.
using Registry = std::map<QString, std::weak_ptr<SharedGifEntry>>;
Registry &registry()
{
    static auto *entries = new Registry;
    return *entries;
}

// GUI thread only: tells entries apart even when one is allocated where an
// earlier one was.
quint64 nextEntrySerial()
{
    static quint64 serial = 0;
    return ++serial;
}

QString entryKey(const QString &source, const QString &sceneKey)
{
    return source + QChar(0x001f) + sceneKey;
}

struct GifNode final : QSGSimpleTextureNode {
    quint64 revision = 0;
};

template <typename T> bool assignIfChanged(T &field, const T &value)
{
    if (field == value) return false;
    field = value;
    return true;
}

} // namespace

// The decoder and current image of one scene. Its methods never emit signals
// and never call into QML; viewers publish its state themselves.
struct SharedGifEntry {
    // What a viewer sync carries: anything (error, viewers, decoder), or only a
    // newly published frame, which a paused viewer that shows a frame skips.
    enum class Sync { All, Frames };
    struct Progress {
        bool published = false;   // `image` and `frame` changed
        bool failed = false;      // `error` was set
        bool behind = false;      // the wanted frame is still ahead of the reader
    };

    SharedGifEntry(QString registryKey, QString file)
        : key(std::move(registryKey)), path(std::move(file)), serial(nextEntrySerial())
    {
        holdTimer.setSingleShot(true);
        // Owned by this entry, so the timer and its connection die with it.
        QObject::connect(&holdTimer, &QTimer::timeout, &holdTimer, [this] {
            if (reader && !anyMotion()) {
                releaseDecoder();
                syncViewersExcept(nullptr, Sync::All);
            }
        });
        const QFileInfo info(path);
        if (!info.isAbsolute() || !info.isFile() || info.size() <= 0 || info.size() > MaxGifBytes) {
            error = QStringLiteral("GIF unavailable or exceeds 128 MiB");
            return;
        }
        QImageReader probe(path);
        if (probe.format().toLower() != QByteArrayLiteral("gif")) {
            error = QStringLiteral("Source is not a GIF");
            return;
        }
        const QSize dimensions = probe.size();
        frameCount = probe.imageCount();
        if (dimensions.width() < 1 || dimensions.height() < 1
                || dimensions.width() > MaxGifWidth || dimensions.height() > MaxGifHeight
                || frameCount < 1 || frameCount > MaxGifFrames) {
            error = QStringLiteral("GIF exceeds prepared size or frame limits");
        }
    }

    ~SharedGifEntry()
    {
        // Runs when the last holder lets go; drop the registry slot unless a
        // newer entry already took it.
        Registry &entries = registry();
        const auto found = entries.find(key);
        if (found != entries.end() && found->second.expired())
            entries.erase(found);
    }

    SharedGifEntry(const SharedGifEntry &) = delete;
    SharedGifEntry &operator=(const SharedGifEntry &) = delete;

    bool anyMotion() const
    {
        return std::any_of(viewers.begin(), viewers.end(),
                           [](const SharedGifFrame *viewer) { return viewer->motionAllowed(); });
    }

    // Reads toward frame `wanted` for about one slice (at least one frame) and
    // publishes it once reached. GIF frames are composited from the previous
    // ones, so a seek back rewinds (a new reader) and a seek ahead reads
    // through. Until the wanted frame is reached the current image stays; a
    // scene without one publishes the first frame it reads.
    Progress seek(int wanted)
    {
        Progress progress;
        if (!error.isEmpty() || wanted < 0 || wanted >= frameCount) return progress;
        if (wanted == frame && !image.isNull()) return progress;
        if (!reader || wanted <= readerFrame) {
            reader = std::make_unique<QImageReader>(path, QByteArrayLiteral("gif"));
            readerFrame = -1;
        }
        QElapsedTimer clock;
        clock.start();
        QImage decoded;
        while (readerFrame < wanted) {
            decoded = QImage();   // unshared, so the reader composites the next frame without a copy
            if (!reader->read(&decoded) || decoded.isNull()) {
                fail(readerFrame < 0 ? QStringLiteral("GIF first frame could not be decoded")
                                     : QStringLiteral("GIF frame could not be decoded"));
                progress.failed = true;
                return progress;
            }
            ++readerFrame;
            if (readerFrame < wanted && clock.nsecsElapsed() >= ReadSliceNs) break;
        }
        progress.behind = readerFrame < wanted;
        if (!progress.behind || image.isNull()) {
            // One conversion here instead of one per window on the render threads.
            image = decoded.convertToFormat(QImage::Format_RGBA8888_Premultiplied);
            frame = readerFrame;
            ++decodedFrames;
            progress.published = true;
        }
        return progress;
    }

    // Decides the decoder's fate after a change: kept while a viewer plays;
    // with nothing playing, released at once when reading back to the held
    // frame is cheap, else when the hold time passes without play. Returns
    // whether it was released now.
    bool holdOrReleaseDecoder()
    {
        if (!reader || anyMotion()) {
            holdTimer.stop();
            return false;
        }
        if (frame < CheapFrames || decoderHoldMs() == 0) {
            releaseDecoder();
            return true;
        }
        if (!holdTimer.isActive())
            holdTimer.start(decoderHoldMs());
        return false;
    }

    void releaseDecoder()
    {
        holdTimer.stop();
        reader.reset();
        readerFrame = -1;
    }

    void fail(const QString &message)
    {
        error = message;
        releaseDecoder();
        image = QImage();
        frame = -1;
    }

    void syncViewersExcept(const SharedGifFrame *except, Sync what) const
    {
        for (SharedGifFrame *viewer : viewers)
            if (viewer != except && (what == Sync::All || !viewer->holdsFrame(serial)))
                viewer->scheduleSync();
    }

    const QString key;
    const QString path;
    const quint64 serial;
    QString error;
    std::vector<SharedGifFrame *> viewers;   // removed by detach() before a viewer dies
    std::unique_ptr<QImageReader> reader;
    int readerFrame = -1;                    // the frame the reader read last
    QTimer holdTimer;                        // runs while nothing plays and the decoder is kept
    QImage image;
    int frameCount = 0;
    int frame = -1;                          // the frame `image` shows
    int decodedFrames = 0;                   // frames published since the entry was created
};

SharedGifFrame::SharedGifFrame(QQuickItem *parent) : QQuickItem(parent)
{
    setFlag(ItemHasContents, true);
}

// Leaves the entry quietly: no signals from a dying object. Remaining viewers
// get a queued sync for their viewer count.
SharedGifFrame::~SharedGifFrame()
{
    detach();
}

void SharedGifFrame::setSource(const QString &value)
{
    if (m_source == value) return;
    detach();
    m_source = value;
    attach();
    advance();
    QPointer<SharedGifFrame> self(this);
    emit sourceChanged();
    if (self) syncFromEntry();
}

void SharedGifFrame::setSceneKey(const QString &value)
{
    if (m_sceneKey == value) return;
    detach();
    m_sceneKey = value;
    attach();
    advance();
    QPointer<SharedGifFrame> self(this);
    emit sceneKeyChanged();
    if (self) syncFromEntry();
}

void SharedGifFrame::setSceneTimeMs(qreal value)
{
    if (!std::isfinite(value)) value = 0;
    value = std::max(qreal(0), value);
    if (m_sceneTimeMs == value) return;
    m_sceneTimeMs = value;
    advance();
    QPointer<SharedGifFrame> self(this);
    emit sceneTimeMsChanged();
    if (self) syncFromEntry();
}

void SharedGifFrame::setDurationMs(qreal value)
{
    if (!std::isfinite(value) || value <= 0 || value > 20000) value = 0;
    if (m_durationMs == value) return;
    m_durationMs = value;
    advance();
    QPointer<SharedGifFrame> self(this);
    emit durationMsChanged();
    if (self) syncFromEntry();
}

void SharedGifFrame::setMotionAllowed(bool value)
{
    if (m_motionAllowed == value) return;
    m_motionAllowed = value;
    advance();
    QPointer<SharedGifFrame> self(this);
    emit motionAllowedChanged();
    if (self) syncFromEntry();
}

void SharedGifFrame::detach()
{
    std::shared_ptr<SharedGifEntry> entry = std::move(m_entry);
    if (!entry) return;
    auto &viewers = entry->viewers;
    viewers.erase(std::remove(viewers.begin(), viewers.end(), this), viewers.end());
    entry->holdOrReleaseDecoder();
    entry->syncViewersExcept(nullptr, SharedGifEntry::Sync::All);   // the viewer count changed
}   // the last holder destroys the entry here

void SharedGifFrame::attach()
{
    if (m_source.isEmpty()) return;
    const QString key = entryKey(m_source, m_sceneKey);
    std::shared_ptr<SharedGifEntry> entry = registry()[key].lock();
    if (!entry) {
        entry = std::make_shared<SharedGifEntry>(key, m_source);
        registry()[key] = entry;
    }
    entry->viewers.push_back(this);
    entry->syncViewersExcept(this, SharedGifEntry::Sync::All);
    m_entry = std::move(entry);
}

void SharedGifFrame::advance()
{
    const std::shared_ptr<SharedGifEntry> entry = m_entry;   // alive for this whole call
    if (!entry) return;
    SharedGifEntry::Progress progress;
    if (entry->error.isEmpty() && entry->frameCount > 0) {
        if (m_motionAllowed) {
            const double count = entry->frameCount;
            const double duration = m_durationMs > 0 ? double(m_durationMs) : count * 100.0;
            const double phase = std::fmod(double(m_sceneTimeMs), duration);
            progress = entry->seek(std::clamp(int(std::floor(phase * count / duration)), 0, entry->frameCount - 1));
        } else if (entry->image.isNull()) {
            progress = entry->seek(0);   // a paused scene shows its first frame
        }
    }
    const bool released = entry->holdOrReleaseDecoder();
    if (progress.failed || released)
        entry->syncViewersExcept(this, SharedGifEntry::Sync::All);
    else if (progress.published)
        entry->syncViewersExcept(this, SharedGifEntry::Sync::Frames);
    if (progress.behind)
        scheduleCatchUp();
}

bool SharedGifFrame::holdsFrame(quint64 entrySerial) const
{
    return !m_motionAllowed && !m_image.isNull() && m_imageEntry == entrySerial;
}

void SharedGifFrame::scheduleSync()
{
    if (m_syncQueued) return;
    m_syncQueued = true;
    // Bound to this item: Qt discards the call if the item is destroyed first.
    QMetaObject::invokeMethod(this, [this] { syncFromEntry(); }, Qt::QueuedConnection);
}

void SharedGifFrame::scheduleCatchUp()
{
    if (m_catchUpQueued) return;
    m_catchUpQueued = true;
    // The next slice of reading, after the events that queued up meanwhile.
    QMetaObject::invokeMethod(this, [this] {
        m_catchUpQueued = false;
        advance();
        syncFromEntry();
    }, Qt::QueuedConnection);
}

void SharedGifFrame::syncFromEntry()
{
    m_syncQueued = false;
    const SharedGifEntry *entry = m_entry.get();
    const bool wasReady = ready();
    bool imageChanged = false;
    bool currentFrame = false;
    // A paused viewer keeps the frame it shows while other viewers of its scene
    // play on; an error, another entry or having no frame yet still replace it.
    if (!(entry && entry->error.isEmpty() && holdsFrame(entry->serial))) {
        const QImage image = entry ? entry->image : QImage();
        if (m_image.cacheKey() != image.cacheKey()) {
            m_image = image;
            ++m_revision;
            imageChanged = true;
        }
        m_imageEntry = entry ? entry->serial : 0;
        currentFrame = assignIfChanged(m_currentFrame, entry ? entry->frame : -1);
    }
    const bool error = assignIfChanged(m_error, entry ? entry->error : QString());
    const bool frameCount = assignIfChanged(m_frameCount, entry ? entry->frameCount : 0);
    const bool decoderActive = assignIfChanged(m_decoderActive, entry != nullptr && entry->reader != nullptr);
    const bool sharedViewers = assignIfChanged(m_sharedViewers, entry ? int(entry->viewers.size()) : 0);
    const bool decodedFrames = assignIfChanged(m_decodedFrames, entry ? entry->decodedFrames : 0);
    const bool retainedBytes = assignIfChanged(m_retainedBytes, qint64(m_image.sizeInBytes()));
    const bool readyNow = ready();
    if (imageChanged)
        update();

    // All state is assigned before any signal: a handler that reads this item
    // sees it whole. Stop if a handler destroyed the item.
    QPointer<SharedGifFrame> self(this);
    const auto notify = [&](bool changed, void (SharedGifFrame::*signal)()) {
        if (changed && self) emit (this->*signal)();
    };
    notify(error, &SharedGifFrame::errorChanged);
    notify(frameCount, &SharedGifFrame::frameCountChanged);
    notify(currentFrame, &SharedGifFrame::currentFrameChanged);
    notify(decoderActive, &SharedGifFrame::decoderActiveChanged);
    notify(sharedViewers, &SharedGifFrame::sharedViewersChanged);
    notify(decodedFrames, &SharedGifFrame::decodedFramesChanged);
    notify(retainedBytes, &SharedGifFrame::retainedBytesChanged);
    notify(wasReady != readyNow, &SharedGifFrame::readyChanged);
}

void SharedGifFrame::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry)
{
    QQuickItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.size() != oldGeometry.size()) update();
}

QSGNode *SharedGifFrame::updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *)
{
    auto *node = static_cast<GifNode *>(oldNode);
    QQuickWindow *view = window();
    if (m_image.isNull() || width() <= 0 || height() <= 0 || !view) {
        delete node;
        return nullptr;
    }
    if (!node) {
        node = new GifNode;
        node->setOwnsTexture(true);
        node->setFiltering(QSGTexture::Linear);
    }
    if (!node->texture() || node->revision != m_revision) {
        QSGTexture *texture = view->createTextureFromImage(m_image);
        if (!texture) {
            delete node;
            return nullptr;
        }
        node->setTexture(texture);   // deletes the previous texture: the node owns it
        node->revision = m_revision;
    }
    const double imageWidth = m_image.width();
    const double imageHeight = m_image.height();
    const double targetRatio = width() / height();
    QRectF crop(0, 0, imageWidth, imageHeight);
    if (imageWidth / imageHeight > targetRatio) {
        const double cropWidth = imageHeight * targetRatio;
        crop = QRectF((imageWidth - cropWidth) / 2, 0, cropWidth, imageHeight);
    } else {
        const double cropHeight = imageWidth / targetRatio;
        crop = QRectF(0, (imageHeight - cropHeight) / 2, imageWidth, cropHeight);
    }
    node->setRect(QRectF(0, 0, width(), height()));
    node->setSourceRect(crop);
    return node;
}
