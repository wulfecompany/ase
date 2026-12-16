// Ase's bridge to the Blackmagic RAW SDK. Based on the SDK's ExtractFrame sample.
#include "include/CBRAW.h"
#include "BlackmagicRawAPI.h"

#include <CoreFoundation/CoreFoundation.h>
#include <atomic>
#include <mutex>
#include <string.h>

namespace {

std::mutex gFactoryMutex;
IBlackmagicRawFactory *gFactory = nullptr;

IBlackmagicRawFactory *factory() {
    std::lock_guard<std::mutex> lock(gFactoryMutex);
    return gFactory;
}

CFStringRef makeString(const char *s) {
    return CFStringCreateWithCString(kCFAllocatorDefault, s, kCFStringEncodingUTF8);
}

/// Opens a codec and clip; releases both when it goes out of scope.
struct OpenClip {
    IBlackmagicRaw *codec = nullptr;
    IBlackmagicRawClip *clip = nullptr;

    explicit OpenClip(const char *path) {
        IBlackmagicRawFactory *f = factory();
        if (!f) return;
        if (f->CreateCodec(&codec) != S_OK) { codec = nullptr; return; }
        CFStringRef name = makeString(path);
        if (!name || codec->OpenClip(name, &clip) != S_OK) clip = nullptr;
        if (name) CFRelease(name);
    }
    ~OpenClip() {
        if (clip) clip->Release();
        if (codec) codec->Release();
    }
    bool ok() const { return codec && clip; }
};

class FrameCallback : public IBlackmagicRawCallback {
public:
    BlackmagicRawResolutionScale scale = blackmagicRawResolutionScaleQuarter;
    ase_braw_frame_cb callback = nullptr;
    void *context = nullptr;
    std::atomic<int> delivered{0};

    void ReadComplete(IBlackmagicRawJob *readJob, HRESULT result, IBlackmagicRawFrame *frame) override {
        void *slot = nullptr;
        readJob->GetUserData(&slot);
        IBlackmagicRawJob *decodeJob = nullptr;
        if (result == S_OK) {
            frame->SetResolutionScale(scale);
            frame->SetResourceFormat(blackmagicRawResourceFormatRGBAU8);
            result = frame->CreateJobDecodeAndProcessFrame(nullptr, nullptr, &decodeJob);
        }
        if (result == S_OK) {
            decodeJob->SetUserData(slot);
            result = decodeJob->Submit();
            if (result != S_OK) decodeJob->Release();
        }
        readJob->Release();
    }

    void ProcessComplete(IBlackmagicRawJob *job, HRESULT result, IBlackmagicRawProcessedImage *image) override {
        void *slot = nullptr;
        job->GetUserData(&slot);
        uint32_t width = 0, height = 0, size = 0;
        void *data = nullptr;
        BlackmagicRawResourceType type = 0;
        if (result == S_OK && image->GetWidth(&width) == S_OK && image->GetHeight(&height) == S_OK &&
            image->GetResourceSizeBytes(&size) == S_OK && image->GetResource(&data) == S_OK &&
            image->GetResourceType(&type) == S_OK && type == blackmagicRawResourceTypeBufferCPU && data) {
            callback(context, (uint32_t)(uintptr_t)slot, width, height, data, size);
            delivered++;
        }
        job->Release();
    }

    void DecodeComplete(IBlackmagicRawJob *, HRESULT) override {}
    void TrimProgress(IBlackmagicRawJob *, float) override {}
    void TrimComplete(IBlackmagicRawJob *, HRESULT) override {}
    void SidecarMetadataParseWarning(IBlackmagicRawClip *, CFStringRef, uint32_t, CFStringRef) override {}
    void SidecarMetadataParseError(IBlackmagicRawClip *, CFStringRef, uint32_t, CFStringRef) override {}
    void PreparePipelineComplete(void *, HRESULT) override {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, LPVOID *) override { return E_NOTIMPL; }
    ULONG STDMETHODCALLTYPE AddRef(void) override { return 0; }
    ULONG STDMETHODCALLTYPE Release(void) override { return 0; }
};

} // namespace

extern "C" int ase_braw_load(const char *frameworksFolder) {
    {
        std::lock_guard<std::mutex> lock(gFactoryMutex);
        if (gFactory) return 1;
    }
    CFStringRef folder = makeString(frameworksFolder);
    if (!folder) return 0;
    IBlackmagicRawFactory *f = CreateBlackmagicRawFactoryInstanceFromPath(folder);
    CFRelease(folder);
    if (!f) return 0;
    std::lock_guard<std::mutex> lock(gFactoryMutex);
    if (gFactory) f->Release(); else gFactory = f;
    return 1;
}

extern "C" int ase_braw_is_loaded(void) { return factory() != nullptr; }

extern "C" int ase_braw_read_info(const char *path, ase_braw_info *out) {
    memset(out, 0, sizeof(*out));
    OpenClip open(path);
    if (!open.ok()) return 0;
    open.clip->GetWidth(&out->width);
    open.clip->GetHeight(&out->height);
    open.clip->GetFrameRate(&out->frameRate);
    open.clip->GetFrameCount(&out->frameCount);
    CFStringRef camera = nullptr;
    if (open.clip->GetCameraType(&camera) == S_OK && camera) {
        CFStringGetCString(camera, out->camera, sizeof(out->camera), kCFStringEncodingUTF8);
        CFRelease(camera);
    }
    return out->width > 0 ? 1 : 0;
}

extern "C" int ase_braw_extract_frames(const char *path, const uint64_t *frames, int count, int scale,
                                       ase_braw_frame_cb callback, void *context) {
    OpenClip open(path);
    if (!open.ok() || count <= 0) return 0;
    FrameCallback cb;
    static const BlackmagicRawResolutionScale scales[] = {
        blackmagicRawResolutionScaleFull, blackmagicRawResolutionScaleHalf,
        blackmagicRawResolutionScaleQuarter, blackmagicRawResolutionScaleEighth};
    cb.scale = scales[(scale < 0 || scale > 3) ? 2 : scale];
    cb.callback = callback;
    cb.context = context;
    if (open.codec->SetCallback(&cb) != S_OK) return 0;

    uint64_t total = 0;
    open.clip->GetFrameCount(&total);
    for (int i = 0; i < count; i++) {
        uint64_t index = frames[i];
        if (total > 0 && index >= total) index = total - 1;
        IBlackmagicRawJob *job = nullptr;
        if (open.clip->CreateJobReadFrame(index, &job) != S_OK) continue;
        job->SetUserData((void *)(uintptr_t)i);
        if (job->Submit() != S_OK) { job->Release(); continue; }
    }
    open.codec->FlushJobs();
    open.codec->SetCallback(nullptr);
    return cb.delivered.load();
}
