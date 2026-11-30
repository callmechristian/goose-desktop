#pragma once

#include <QImage>
#include <QQuickItem>
#include <QString>

#include <memory>

struct SharedGifEntry;

// One crop of a GIF frame that every viewer of the same (source, sceneKey)
// shares: one decoder and one current image per scene, uploaded by each window.
//
// Lifetime rules (all on the GUI thread):
// - Viewers hold the shared entry by shared_ptr; the registry holds weak_ptrs,
//   so an entry lives exactly as long as a viewer (or a running operation) uses it.
// - Entry operations never emit signals. A viewer publishes the entry's state
//   to its own properties at the end of its own setter, and other viewers of
//   the entry get a queued, coalesced sync bound to their lifetime. No QML runs
//   while an entry is being mutated, and the destructor emits nothing.
//
// Playback rules:
// - A viewer with motion shows the frame its clock selects. A paused viewer
//   keeps the frame it shows, also while other viewers of its scene play on
//   (a Flow member on a covered output stops changing; it takes the current
//   frame again when it resumes).
// - GIF frames build on each other, so reaching frame N means reading frames
//   0..N. That reading runs in slices of about 12 ms on the GUI thread, each
//   continued from the event loop; until the wanted frame is reached the
//   current one stays on screen. No resume or seek blocks the thread longer.
// - The decoder (reader position) outlives a pause for a while, so a resume
//   reads only the frames that are due: it is released when nothing has played
//   for 30 s (GOOSE_GIF_DECODER_HOLD_MS), or at once when the held frame is one
//   of the first few (reading back to it is cheap).
class SharedGifFrame : public QQuickItem
{
    Q_OBJECT
    Q_PROPERTY(QString source READ source WRITE setSource NOTIFY sourceChanged)
    Q_PROPERTY(QString sceneKey READ sceneKey WRITE setSceneKey NOTIFY sceneKeyChanged)
    Q_PROPERTY(qreal sceneTimeMs READ sceneTimeMs WRITE setSceneTimeMs NOTIFY sceneTimeMsChanged)
    Q_PROPERTY(qreal durationMs READ durationMs WRITE setDurationMs NOTIFY durationMsChanged)
    Q_PROPERTY(bool motionAllowed READ motionAllowed WRITE setMotionAllowed NOTIFY motionAllowedChanged)
    Q_PROPERTY(bool ready READ ready NOTIFY readyChanged)
    Q_PROPERTY(QString error READ error NOTIFY errorChanged)
    Q_PROPERTY(int frameCount READ frameCount NOTIFY frameCountChanged)
    Q_PROPERTY(int currentFrame READ currentFrame NOTIFY currentFrameChanged)
    Q_PROPERTY(bool decoderActive READ decoderActive NOTIFY decoderActiveChanged)
    Q_PROPERTY(int sharedViewers READ sharedViewers NOTIFY sharedViewersChanged)
    Q_PROPERTY(int decodedFrames READ decodedFrames NOTIFY decodedFramesChanged)
    Q_PROPERTY(qint64 retainedBytes READ retainedBytes NOTIFY retainedBytesChanged)

public:
    explicit SharedGifFrame(QQuickItem *parent = nullptr);
    ~SharedGifFrame() override;

    QString source() const { return m_source; }
    QString sceneKey() const { return m_sceneKey; }
    qreal sceneTimeMs() const { return m_sceneTimeMs; }
    qreal durationMs() const { return m_durationMs; }
    bool motionAllowed() const { return m_motionAllowed; }
    bool ready() const { return !m_image.isNull() && m_error.isEmpty(); }
    QString error() const { return m_error; }
    int frameCount() const { return m_frameCount; }
    int currentFrame() const { return m_currentFrame; }
    bool decoderActive() const { return m_decoderActive; }
    int sharedViewers() const { return m_sharedViewers; }
    int decodedFrames() const { return m_decodedFrames; }
    qint64 retainedBytes() const { return m_retainedBytes; }

    void setSource(const QString &value);
    void setSceneKey(const QString &value);
    void setSceneTimeMs(qreal value);
    void setDurationMs(qreal value);
    void setMotionAllowed(bool value);

signals:
    void sourceChanged();
    void sceneKeyChanged();
    void sceneTimeMsChanged();
    void durationMsChanged();
    void motionAllowedChanged();
    void readyChanged();
    void errorChanged();
    void frameCountChanged();
    void currentFrameChanged();
    void decoderActiveChanged();
    void sharedViewersChanged();
    void decodedFramesChanged();
    void retainedBytesChanged();

protected:
    QSGNode *updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *) override;
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;

private:
    friend struct SharedGifEntry;
    void attach();
    void detach();
    void advance();               // read toward the frame this viewer's clock wants
    void syncFromEntry();         // publish entry state; emits, so only at safe points
    void scheduleSync();          // queued, coalesced syncFromEntry()
    void scheduleCatchUp();       // queued, coalesced advance() + syncFromEntry()
    bool holdsFrame(quint64 entrySerial) const;   // paused, showing a frame of that entry

    QString m_source;
    QString m_sceneKey;
    qreal m_sceneTimeMs = 0;
    qreal m_durationMs = 0;
    bool m_motionAllowed = false;
    std::shared_ptr<SharedGifEntry> m_entry;
    bool m_syncQueued = false;
    bool m_catchUpQueued = false;
    // Published state (what QML and updatePaintNode() see).
    QImage m_image;
    quint64 m_imageEntry = 0;     // serial of the entry m_image came from
    QString m_error;
    int m_frameCount = 0;
    int m_currentFrame = -1;
    bool m_decoderActive = false;
    int m_sharedViewers = 0;
    int m_decodedFrames = 0;
    qint64 m_retainedBytes = 0;
    quint64 m_revision = 0;
};
