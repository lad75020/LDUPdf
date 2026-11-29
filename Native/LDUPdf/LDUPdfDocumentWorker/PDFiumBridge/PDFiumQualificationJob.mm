#import "PDFiumQualificationJob.h"
#import "../EngineAdapter/PageTransformNative.h"
#import "../EngineAdapter/TextEditingSupport/T033TextNative.h"
#import "../EngineAdapter/ImageEditingSupport/ImageEditingNative.h"
#import "../EngineAdapter/PresentationSupport/PresentationNative.h"
#import "../EngineAdapter/EditingConservation/EditingConservation.h"
#import "../PlatformPDFAdapter/SelectedContentAuthoring/SelectedContentAuthoring.h"
#if DEBUG
#import "../EditProbe/ContentEditProbe.h"
#import "../EditProbe/ContentResourceConservation.h"
#import "../PlatformPDFAdapter/PDFiumSelectedAppearanceComposer.h"
#endif
#import "../StructuralPDFAdapter/SelectedAppearanceStructural.h"

// Integrate as Objective-C++ with ARC and C++/Objective-C exception unwinding.
#include <PDFium/fpdfview.h>
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_formfill.h>
#include <PDFium/fpdf_javascript.h>
#include <PDFium/fpdf_ppo.h>
#include <PDFium/fpdf_save.h>
#include <PDFium/fpdf_text.h>
#if DEBUG
#include <PDFium/fpdf_transformpage.h>
#endif

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <memory>
#include <new>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

constexpr size_t kInputLimit = 16u * 1024u * 1024u;
constexpr size_t kOutputLimit = 32u * 1024u * 1024u;
constexpr int kPageLimit = 1000;
constexpr int kRasterLimit = 512;
constexpr unsigned kStarted = 1u;
constexpr unsigned kCancelled = 2u;
constexpr unsigned kFinished = 4u;

// Its C++ initializer runs with Objective-C instance construction, avoiding an
// uninitialized atomic or reliance on the C++20-deprecated atomic_init routine.
struct JobState {
    std::atomic<unsigned> flags{0u};
#if DEBUG
    std::atomic<bool> pauseAfterRender{false};
    std::atomic<bool> reachedCheckpoint{false};
    std::mutex pauseMutex;
    std::condition_variable pauseCondition;
    bool released = false;
#endif
};

enum class ErrorCode : NSInteger {
    invalidPDF = 1,
    resourceLimit = 2,
    cancelled = 3,
    verificationFailed = 4,
    unsupportedContent = 5,
};

struct Failure { ErrorCode code; };

[[noreturn]] void Fail(ErrorCode code) { throw Failure{code}; }

bool IsCancelled(const std::atomic<unsigned>& state) noexcept {
    return (state.load(std::memory_order_acquire) & kCancelled) != 0;
}

void CheckCancellation(const std::atomic<unsigned>& state) {
    if (IsCancelled(state)) Fail(ErrorCode::cancelled);
}

// All job instances use this single process-wide gate, including init/teardown.
// The parent must give this prototype exclusive PDFium lifecycle ownership:
// unrelated PDFium clients cannot safely initialize/destroy the same library
// independently. These metrics cover only calls routed through this gate.
struct ProcessState {
    std::mutex mutex;
    unsigned activeNativeCalls = 0;
    unsigned maxActiveNativeCalls = 0;
};

ProcessState& Process() {
    static ProcessState process;
    return process;
}

struct Lifetimes {
    size_t acquired = 0;
    size_t relinquished = 0;
    unsigned initialized = 0;
    unsigned destroyed = 0;
};

class NativeContext {
public:
    NativeContext(ProcessState& process, Lifetimes& lifetimes) noexcept
        : process_(process), lifetimes(lifetimes) {}

    template <typename Function>
    auto Call(Function function) -> decltype(function()) {
        struct ActiveCall {
            ProcessState& process;
            explicit ActiveCall(ProcessState& p) noexcept : process(p) {
                ++process.activeNativeCalls;
                process.maxActiveNativeCalls =
                    std::max(process.maxActiveNativeCalls, process.activeNativeCalls);
            }
            ~ActiveCall() { --process.activeNativeCalls; }
        } active(process_);
        return function();
    }

private:
    ProcessState& process_;
public:
    Lifetimes& lifetimes;
};

class Library final {
public:
    explicit Library(NativeContext& context) : context_(context) {
        FPDF_LIBRARY_CONFIG config{};
        config.version = 2;
        config.m_pIsolate = nullptr;
        config.m_v8EmbedderSlot = 0;
        // No embedder isolate, platform, JS callbacks or form environment.
        // Pinned headers say nullptr may CREATE an isolate in a V8 build;
        // version 2 has no runtime switch disabling V8. A no-V8 binary must
        // therefore be selected/qualified by the parent if required.
        context_.Call([&] { FPDF_InitLibraryWithConfig(&config); });
        ++context_.lifetimes.initialized;
    }
    ~Library() noexcept {
        context_.Call([] { FPDF_DestroyLibrary(); });
        ++context_.lifetimes.destroyed;
    }
    Library(const Library&) = delete;
    Library& operator=(const Library&) = delete;
private:
    NativeContext& context_;
};

template <typename Handle, void (*Close)(Handle)>
class Owner final {
public:
    Owner(NativeContext& context, Handle handle) noexcept
        : context_(context), handle_(handle) {
        if (handle_) ++context_.lifetimes.acquired;
    }
    ~Owner() noexcept {
        if (handle_) {
            context_.Call([&] { Close(handle_); });
            ++context_.lifetimes.relinquished;
        }
    }
    Handle get() const noexcept { return handle_; }
    explicit operator bool() const noexcept { return handle_ != nullptr; }
    Handle release() noexcept {
        Handle handle = handle_;
        if (handle_) ++context_.lifetimes.relinquished;
        handle_ = nullptr;
        return handle;
    }
    Owner(const Owner&) = delete;
    Owner& operator=(const Owner&) = delete;
private:
    NativeContext& context_;
    Handle handle_;
};

using Document = Owner<FPDF_DOCUMENT, FPDF_CloseDocument>;
using Page = Owner<FPDF_PAGE, FPDF_ClosePage>;
using TextPage = Owner<FPDF_TEXTPAGE, FPDFText_ClosePage>;
using Bitmap = Owner<FPDF_BITMAP, FPDFBitmap_Destroy>;
using Font = Owner<FPDF_FONT, FPDFFont_Close>;
using Object = Owner<FPDF_PAGEOBJECT, FPDFPageObj_Destroy>;

struct MemorySource {
    const uint8_t* bytes;
    size_t length;
    const std::atomic<unsigned>& state;

    static int Read(void* parameter, unsigned long position,
                    unsigned char* buffer, unsigned long size) noexcept {
        const auto& source = *static_cast<const MemorySource*>(parameter);
        if (IsCancelled(source.state) || !buffer || position > source.length ||
            size > source.length - position) return 0;
        std::memcpy(buffer, source.bytes + position, size);
        return 1;
    }
};

// Public inheritance makes the callback's base-to-derived cast well-defined;
// it does not depend on container layout or reinterpret_cast of a first member.
struct MemoryWriter final : FPDF_FILEWRITE {
    const std::atomic<unsigned>& state;
    std::vector<uint8_t> bytes;
    bool failed = false;
    ErrorCode failure = ErrorCode::verificationFailed;

    explicit MemoryWriter(const std::atomic<unsigned>& state) noexcept
        : FPDF_FILEWRITE{1, &Write}, state(state) {}

    int Reject(ErrorCode code) noexcept {
        failed = true;
        failure = code;
        return 0;
    }

    static int Write(FPDF_FILEWRITE* base, const void* data,
                     unsigned long size) noexcept {
        auto& writer = *static_cast<MemoryWriter*>(base);
        if (writer.failed) return 0;
        if (IsCancelled(writer.state)) return writer.Reject(ErrorCode::cancelled);
        if (size > kOutputLimit - writer.bytes.size())
            return writer.Reject(ErrorCode::resourceLimit);
        if (size == 0) return 1;
        if (!data) return writer.Reject(ErrorCode::verificationFailed);
        // No exception may escape through the C writer callback.
        try {
            const size_t required = writer.bytes.size() + size;
            if (required > writer.bytes.capacity()) {
                const size_t growth = std::max<size_t>(4096, writer.bytes.capacity() * 2);
                writer.bytes.reserve(std::min(kOutputLimit, std::max(required, growth)));
            }
            const auto* block = static_cast<const uint8_t*>(data);
            writer.bytes.insert(writer.bytes.end(), block, block + size);
            return 1;
        } catch (const std::bad_alloc&) {
            return writer.Reject(ErrorCode::resourceLimit);
        } catch (const std::length_error&) {
            return writer.Reject(ErrorCode::resourceLimit);
        } catch (...) {
            return writer.Reject(ErrorCode::verificationFailed);
        }
    }
};

void GuardContent(NativeContext& native, FPDF_DOCUMENT document) {
    const int form = native.Call([&] { return FPDF_GetFormType(document); });
    if (form == FORMTYPE_XFA_FULL || form == FORMTYPE_XFA_FOREGROUND)
        Fail(ErrorCode::unsupportedContent);
    if (form != FORMTYPE_NONE && form != FORMTYPE_ACRO_FORM)
        Fail(ErrorCode::unsupportedContent);
    const int actions = native.Call([&] {
        return FPDFDoc_GetJavaScriptActionCount(document);
    });
    if (actions < 0) Fail(ErrorCode::verificationFailed);
    if (actions > 0) Fail(ErrorCode::unsupportedContent);
    // This is a narrow guard after parsing, not a hostile-PDF parser or sanitizer.
    // The document action count does not enumerate every page/annotation action,
    // launch/URI entry, embedded payload or parser/decompression hazard. No form
    // actions, JavaScript evaluation, Launch or URI APIs are invoked here.
}

void RenderFirstPage(NativeContext& native, FPDF_PAGE page,
                     const std::atomic<unsigned>& state) {
    CheckCancellation(state);
    const double width = native.Call([&] { return FPDF_GetPageWidthF(page); });
    const double height = native.Call([&] { return FPDF_GetPageHeightF(page); });
    if (!std::isfinite(width) || !std::isfinite(height) || width <= 0 || height <= 0)
        Fail(ErrorCode::invalidPDF);
    const double scale = kRasterLimit / std::max(width, height);
    const int pixelsWide = std::max(1, std::min(kRasterLimit,
        static_cast<int>(std::ceil(width * scale))));
    const int pixelsHigh = std::max(1, std::min(kRasterLimit,
        static_cast<int>(std::ceil(height * scale))));
    Bitmap bitmap(native, native.Call([&] {
        return FPDFBitmap_Create(pixelsWide, pixelsHigh, 1);
    }));
    if (!bitmap) Fail(ErrorCode::resourceLimit);
    if (!native.Call([&] {
        return FPDFBitmap_FillRect(bitmap.get(), 0, 0, pixelsWide, pixelsHigh, 0xFFFFFFFFu);
    })) Fail(ErrorCode::verificationFailed);
    CheckCancellation(state);
    native.Call([&] {
        FPDF_RenderPageBitmap(bitmap.get(), page, 0, 0, pixelsWide, pixelsHigh, 0, 0);
    });
    CheckCancellation(state);
    // The render API returns void. A valid bounded buffer is an API/lifetime
    // observation, not proof of visual fidelity; blank pages remain legitimate.
    if (!native.Call([&] { return FPDFBitmap_GetBuffer(bitmap.get()); }) ||
        native.Call([&] { return FPDFBitmap_GetStride(bitmap.get()); }) != pixelsWide * 4)
        Fail(ErrorCode::verificationFailed);
}

void InsertMarker(NativeContext& native, FPDF_DOCUMENT document,
                  FPDF_PAGE page, FPDF_FONT font) {
    Object marker(native, native.Call([&] {
        return FPDFPageObj_CreateTextObj(document, font, 12.0f);
    }));
    if (!marker) Fail(ErrorCode::verificationFailed);
    // Marker: LDUPDF_E1_PUBLIC_API.
    // PDFium takes UTF-16LE, not wchar_t. This target is Apple Silicon (LE).
    static const FPDF_WCHAR text[] = {
        'L', 'D', 'U', 'P', 'D', 'F', '_', 'E', '1', '_',
        'P', 'U', 'B', 'L', 'I', 'C', '_', 'A', 'P', 'I', 0
    };
    if (!native.Call([&] { return FPDFText_SetText(marker.get(), text); }) ||
        !native.Call([&] { return FPDFPageObj_SetFillColor(marker.get(), 0, 0, 0, 255); }))
        Fail(ErrorCode::verificationFailed);

    FS_RECTF visible{};
    float left = 0, bottom = 0, right = 0, top = 0;
    if (!native.Call([&] { return FPDF_GetPageBoundingBox(page, &visible); }) ||
        !native.Call([&] {
            return FPDFPageObj_GetBounds(marker.get(), &left, &bottom, &right, &top);
        })) Fail(ErrorCode::verificationFailed);
    const double pageWidth = double(visible.right) - visible.left;
    const double pageHeight = double(visible.top) - visible.bottom;
    const double textWidth = double(right) - left;
    const double textHeight = double(top) - bottom;
    if (!std::isfinite(visible.left) || !std::isfinite(visible.bottom) ||
        !std::isfinite(pageWidth) || !std::isfinite(pageHeight) ||
        !std::isfinite(left) || !std::isfinite(bottom) ||
        !std::isfinite(textWidth) || !std::isfinite(textHeight) ||
        pageWidth <= 0 || pageHeight <= 0 || textWidth <= 0 || textHeight <= 0)
        Fail(ErrorCode::unsupportedContent);
    // Known location: marker bounds start 36 pt from the visible lower-left
    // on ordinary pages. Small pages use a 10% inset and shrink-to-fit text.
    const double inset = std::min(36.0, std::min(pageWidth, pageHeight) * 0.1);
    const double scale = std::min(1.0, std::min((pageWidth - 2 * inset) / textWidth,
                                               (pageHeight - 2 * inset) / textHeight));
    const FS_MATRIX matrix{static_cast<float>(scale), 0, 0, static_cast<float>(scale),
        static_cast<float>(visible.left + inset - left * scale),
        static_cast<float>(visible.bottom + inset - bottom * scale)};
    if (!(matrix.a > 0) || !std::isfinite(matrix.e) || !std::isfinite(matrix.f))
        Fail(ErrorCode::unsupportedContent);
    if (!native.Call([&] { return FPDFPageObj_TransformF(marker.get(), &matrix); }))
        Fail(ErrorCode::verificationFailed);
    if (!native.Call([&] {
        return FPDFPageObj_GetBounds(marker.get(), &left, &bottom, &right, &top);
    })) Fail(ErrorCode::verificationFailed);
    // Reject geometry whose float representation cannot retain a visible,
    // nondegenerate marker inside the displayed page box.
    constexpr double tolerance = 0.01;
    if (!std::isfinite(left) || !std::isfinite(bottom) ||
        !std::isfinite(right) || !std::isfinite(top) || right <= left || top <= bottom ||
        left < double(visible.left) - tolerance || bottom < double(visible.bottom) - tolerance ||
        right > double(visible.right) + tolerance || top > double(visible.top) + tolerance)
        Fail(ErrorCode::unsupportedContent);

    // The PINNED API returns BOOL and consumes/frees the object even on failure.
    // Relinquish ownership before calling, so failure never double-destroys it.
    FPDF_PAGEOBJECT transferredMarker = marker.release();
    if (!native.Call([&] { return FPDFPage_InsertObject(page, transferredMarker); }))
        Fail(ErrorCode::verificationFailed);

    Object temporary(native, native.Call([] {
        return FPDFPageObj_CreateNewRect(0, 0, 1, 1);
    }));
    if (!temporary) Fail(ErrorCode::verificationFailed);
    FPDF_PAGEOBJECT borrowedTemporary = temporary.release();
    if (!native.Call([&] { return FPDFPage_InsertObject(page, borrowedTemporary); }))
        Fail(ErrorCode::verificationFailed);
    if (!native.Call([&] { return FPDFPage_RemoveObject(page, borrowedTemporary); }))
        Fail(ErrorCode::verificationFailed); // Page still owns it on failure.
    {
        Object removed(native, borrowedTemporary); // Successful removal returns ownership.
    } // Destroy only after removal, before regenerating page content.
    if (!native.Call([&] { return FPDFPage_GenerateContent(page); }))
        Fail(ErrorCode::verificationFailed);
}

struct Result {
    std::vector<uint8_t> bytes;
    int pageCount = 0;
    int importedPages = 0;
    int textCharacters = 0;
    unsigned maxActiveNativeCalls = 0;
    bool lifecycleBalanced = false;
};

Result Qualify(const uint8_t* bytes, size_t length, JobState& job) {
    const auto& state = job.flags;
    ProcessState& process = Process();
    std::lock_guard<std::mutex> lock(process.mutex);
    CheckCancellation(state); // Also covers cancellation while waiting for the mutex.
    Lifetimes lifetimes;
    NativeContext native(process, lifetimes);
    MemoryWriter writer(state);
    Result result;
    {
        Library library(native); // Declared before every handle; destroyed last.
        MemorySource source{bytes, length, state};
        FPDF_FILEACCESS access{};
        access.m_FileLen = static_cast<unsigned long>(length);
        access.m_GetBlock = &MemorySource::Read;
        access.m_Param = &source;
        Document input(native, native.Call([&] { return FPDF_LoadCustomDocument(&access, nullptr); }));
        CheckCancellation(state);
        if (!input) {
            const auto reason = native.Call([] { return FPDF_GetLastError(); });
            if (reason == FPDF_ERR_PASSWORD || reason == FPDF_ERR_SECURITY)
                Fail(ErrorCode::unsupportedContent);
            Fail(ErrorCode::invalidPDF);
        }
        GuardContent(native, input.get());
        result.pageCount = native.Call([&] { return FPDF_GetPageCount(input.get()); });
        if (result.pageCount < 1) Fail(ErrorCode::invalidPDF);
        if (result.pageCount > kPageLimit) Fail(ErrorCode::resourceLimit);
        {
            Page first(native, native.Call([&] { return FPDF_LoadPage(input.get(), 0); }));
            if (!first) Fail(ErrorCode::invalidPDF);
            {
                TextPage text(native, native.Call([&] { return FPDFText_LoadPage(first.get()); }));
                if (!text) Fail(ErrorCode::verificationFailed);
                result.textCharacters = native.Call([&] { return FPDFText_CountChars(text.get()); });
                if (result.textCharacters < 0) Fail(ErrorCode::verificationFailed);
            } // Close text page before any mutation, including on failures.
            RenderFirstPage(native, first.get(), state);
#if DEBUG
            if (job.pauseAfterRender.load(std::memory_order_acquire)) {
                std::unique_lock<std::mutex> pauseLock(job.pauseMutex);
                job.reachedCheckpoint.store(true, std::memory_order_release);
                const bool resumed = job.pauseCondition.wait_for(pauseLock, std::chrono::seconds(30), [&] {
                    return job.released || IsCancelled(state);
                });
                CheckCancellation(state);
                if (!resumed) Fail(ErrorCode::verificationFailed);
            }
#endif
        }

        Document output(native, native.Call([] { return FPDF_CreateNewDocument(); }));
        if (!output) Fail(ErrorCode::verificationFailed);
        for (int index = 0; index < result.pageCount; ++index) {
            CheckCancellation(state);
            const FPDF_BOOL imported = native.Call([&] {
                return FPDF_ImportPagesByIndex(output.get(), input.get(), &index, 1, index);
            });
            CheckCancellation(state);
            if (!imported) Fail(ErrorCode::verificationFailed);
            ++result.importedPages;
        }
        CheckCancellation(state);
        if (native.Call([&] { return FPDF_GetPageCount(output.get()); }) != result.pageCount)
            Fail(ErrorCode::verificationFailed);
        // Keep the loaded font alive through page mutation/save; close the page
        // before the font, both documents before the library and source snapshot.
        Font font(native, native.Call([&] {
            return FPDFText_LoadStandardFont(output.get(), "Helvetica");
        }));
        if (!font) Fail(ErrorCode::verificationFailed);
        {
            Page first(native, native.Call([&] { return FPDF_LoadPage(output.get(), 0); }));
            if (!first) Fail(ErrorCode::verificationFailed);
            InsertMarker(native, output.get(), first.get(), font.get());
        }
        CheckCancellation(state);
        const FPDF_BOOL saved = native.Call([&] {
            return FPDF_SaveAsCopy(output.get(), &writer, FPDF_NO_INCREMENTAL);
        });
        CheckCancellation(state);
        if (writer.failed) Fail(writer.failure);
        if (!saved || writer.bytes.empty()) Fail(ErrorCode::verificationFailed);
        // No reopen by the producing library: parent supplies independent checks.
    } // Pages/objects/font -> output doc -> input doc -> FPDF_DestroyLibrary.
    CheckCancellation(state);
    result.lifecycleBalanced = lifetimes.acquired == lifetimes.relinquished &&
        lifetimes.initialized == 1 && lifetimes.destroyed == 1 &&
        process.activeNativeCalls == 0;
    // Counts ownership acquisitions/releases; transferred children are reclaimed
    // by their page/document, not individually destroyed a second time.
    if (!result.lifecycleBalanced) Fail(ErrorCode::verificationFailed);
    result.maxActiveNativeCalls = process.maxActiveNativeCalls;
    if (result.maxActiveNativeCalls != 1) Fail(ErrorCode::verificationFailed);
    result.bytes.swap(writer.bytes);
    return result;
}

NSDictionary<NSString *, id>* ReportFailure(NSError** error, ErrorCode code) noexcept {
    if (!error) return nil;
    try {
        @try {
            NSString* description = @"The qualification operation failed.";
            switch (code) {
                case ErrorCode::invalidPDF: description = @"The PDF is invalid or could not be loaded."; break;
                case ErrorCode::resourceLimit: description = @"The qualification resource limit was reached."; break;
                case ErrorCode::cancelled: description = @"The qualification was cancelled."; break;
                case ErrorCode::verificationFailed: break;
                case ErrorCode::unsupportedContent: description = @"The PDF contains unsupported content."; break;
            }
            *error = [NSError errorWithDomain:@"LDUPdf.Qualification"
                                        code:static_cast<NSInteger>(code)
                                    userInfo:@{NSLocalizedDescriptionKey: description}];
        } @catch (NSException* exception) {
            (void)exception;
            // Catastrophic allocation failure may prevent even NSError creation.
            // Still return nil; never leak an exception or return partial output.
            *error = nil;
        }
    } catch (...) {
        *error = nil;
    }
    return nil;
}

} // namespace

@implementation LDUPdfPDFiumQualificationJob {
    JobState _job;
}

- (void)cancel {
    unsigned current = _job.flags.load(std::memory_order_acquire);
    while ((current & (kCancelled | kFinished)) == 0) {
        if (_job.flags.compare_exchange_weak(current, current | kCancelled,
                                             std::memory_order_acq_rel,
                                             std::memory_order_acquire)) {
#if DEBUG
            std::lock_guard<std::mutex> lock(_job.pauseMutex);
            _job.pauseCondition.notify_all();
#endif
            return;
        }
    }
}

#if DEBUG
- (void)pauseAfterRenderForQualification {
    _job.pauseAfterRender.store(true, std::memory_order_release);
}
- (BOOL)hasReachedQualificationCheckpoint {
    return _job.reachedCheckpoint.load(std::memory_order_acquire);
}
- (void)releaseQualificationCheckpoint {
    std::lock_guard<std::mutex> lock(_job.pauseMutex);
    _job.released = true;
    _job.pauseCondition.notify_all();
}
#endif

- (nullable NSDictionary<NSString *, id> *)runWithPDFData:(NSData *)data
                                                 error:(NSError * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if ((_job.flags.fetch_or(kStarted, std::memory_order_acq_rel) & kStarted) != 0)
        return ReportFailure(error, ErrorCode::verificationFailed);

    ErrorCode failure = ErrorCode::verificationFailed;
    try {
        @try {
            CheckCancellation(_job.flags);
            if (!data || data.length == 0) Fail(ErrorCode::invalidPDF);
            if (data.length > kInputLimit) Fail(ErrorCode::resourceLimit);
            // Explicit precise lifetime prevents ARC ending the NSData's life at
            // its last bytes/length message while PDFium still reads the pointer.
            NSData* __attribute__((objc_precise_lifetime)) input = [data copy];
            if (!input) Fail(ErrorCode::resourceLimit);
            if (input.length == 0) Fail(ErrorCode::invalidPDF);
            if (input.length > kInputLimit) Fail(ErrorCode::resourceLimit);
            const auto* bytes = static_cast<const uint8_t*>(input.bytes);
            if (!bytes) Fail(ErrorCode::invalidPDF);
            Result result = Qualify(bytes, input.length, _job);
            CheckCancellation(_job.flags);
            NSData* output = [NSData dataWithBytes:result.bytes.data() length:result.bytes.size()];
            if (!output) Fail(ErrorCode::resourceLimit);
            NSDictionary<NSString *, id>* response = @{
                @"outputPDF": output,
                @"pageCount": @(result.pageCount),
                @"importedPages": @(result.importedPages),
                @"textCharacters": @(result.textCharacters),
                @"maxActiveNativeCalls": @(result.maxActiveNativeCalls),
                @"lifecycleBalanced": @(result.lifecycleBalanced)
            };
            if (!response) Fail(ErrorCode::resourceLimit);
            // Linearization point: cancellation wins until all native cleanup
            // AND Foundation result allocation have completed successfully.
            unsigned expected = kStarted;
            if (!_job.flags.compare_exchange_strong(expected, kStarted | kFinished,
                                                    std::memory_order_acq_rel,
                                                    std::memory_order_acquire))
                Fail((expected & kCancelled) ? ErrorCode::cancelled : ErrorCode::verificationFailed);
            return response;
        } @catch (NSException* exception) {
            // Handle ObjC exceptions before a broad C++ catch (which can also
            // catch ObjC exceptions in the unified Apple exception runtime).
            // Never report exception reason/userInfo, which may contain input.
            failure = [exception.name isEqualToString:NSMallocException]
                ? ErrorCode::resourceLimit : ErrorCode::verificationFailed;
        }
    } catch (const Failure& caught) {
        failure = caught.code;
    } catch (const std::bad_alloc&) {
        failure = ErrorCode::resourceLimit;
    } catch (const std::length_error&) {
        failure = ErrorCode::resourceLimit;
    } catch (...) {
        failure = ErrorCode::verificationFailed;
    }
    const unsigned previous = _job.flags.fetch_or(kFinished, std::memory_order_acq_rel);
    if (previous & kCancelled) failure = ErrorCode::cancelled;
    return ReportFailure(error, failure); // Cancellation never returns outputPDF.
}

@end

// Appended to the GREEN PDFiumQualificationJob.mm only. UNRUN source.
#include <PDFium/fpdf_signature.h>
#include <CoreGraphics/CoreGraphics.h>
#include <set>
#include <map>
#include <string>

namespace {
struct StageFailure { NSInteger code; };
[[noreturn]] void StageFail(NSInteger code) { throw StageFailure{code}; }

#if DEBUG
// Diagnostic only. No font is installed, interpreted, rewritten or accepted.
// SFNT/head layout: Microsoft OpenType otff + head specifications. All reads
// are explicit big-endian byte reads after subtraction-based range checks.
constexpr size_t kFontProbeLimit = 4u * 1024u * 1024u;
constexpr size_t kFontTableLimit = 128;
enum FontProbeFact : NSUInteger {
    FontValid = 1, FontSameLength = 2, FontSameTags = 4,
    FontAdjustment = 8, FontModified = 16, FontGlyph = 32,
    FontCmap = 64, FontMetrics = 128, FontProgram = 256,
    FontOther = 512, FontContainer = 1024
};
constexpr uint32_t FontTag(char a, char b, char c, char d) {
    return (uint32_t(a) << 24) | (uint32_t(b) << 16) | (uint32_t(c) << 8) | uint32_t(d);
}
constexpr uint32_t kHeadTag = FontTag('h', 'e', 'a', 'd');
uint32_t FontU32(const uint8_t* p) {
    return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | p[3];
}
struct FontTable { uint32_t tag; size_t record, offset, length; };
struct FontDirectory { std::vector<FontTable> tables; size_t end = 0; };
bool ReadFontDirectory(const uint8_t* bytes, size_t length, FontDirectory& result, bool requireOrder = true) {
    result = {};
    if (!bytes || length < 12 || length > kFontProbeLimit) return false;
    const uint32_t version = FontU32(bytes);
    // Single TrueType SFNT only. TTC/OTTO/WOFF/unknown headers are inconclusive.
    if (version != 0x00010000 && version != FontTag('t', 'r', 'u', 'e')) return false;
    const size_t count = (size_t(bytes[4]) << 8) | bytes[5];
    if (count == 0 || count > kFontTableLimit || count > (length - 12) / 16) return false;
    result.end = 12 + count * 16;
    for (size_t i = 0; i < count; ++i) {
        const size_t record = 12 + i * 16;
        FontTable table{FontU32(bytes + record), record, FontU32(bytes + record + 8), FontU32(bytes + record + 12)};
        if ((requireOrder && !result.tables.empty() && table.tag <= result.tables.back().tag) ||
            table.offset < result.end || table.offset % 4 != 0 || table.offset > length ||
            table.length > length - table.offset) return false;
        result.tables.push_back(table);
    }
    if (!requireOrder) {
        std::sort(result.tables.begin(), result.tables.end(), [](const FontTable& a, const FontTable& b) { return a.tag < b.tag; });
        for (size_t i = 1; i < result.tables.size(); ++i) if (result.tables[i - 1].tag == result.tables[i].tag) return false;
    }
    auto ordered = result.tables;
    std::sort(ordered.begin(), ordered.end(), [](const FontTable& a, const FontTable& b) { return a.offset < b.offset; });
    size_t end = result.end;
    for (const auto& table : ordered) {
        if (table.offset < end) return false; // Reject overlapping/aliased ranges.
        end = table.offset + table.length; // Already bounded by subtraction above.
    }
    for (const auto& table : result.tables) if (table.tag == kHeadTag)
        return table.length >= 54 && FontU32(bytes + table.offset) == 0x00010000 &&
            FontU32(bytes + table.offset + 12) == 0x5f0f3cf5;
    return false;
}
NSUInteger FontTableGroup(uint32_t tag) {
    switch (tag) {
        case FontTag('g','l','y','f'): case FontTag('l','o','c','a'):
        case FontTag('m','a','x','p'): case FontTag('g','v','a','r'): return FontGlyph;
        case FontTag('c','m','a','p'): return FontCmap;
        case FontTag('h','h','e','a'): case FontTag('h','m','t','x'):
        case FontTag('v','h','e','a'): case FontTag('v','m','t','x'):
        case FontTag('O','S','/','2'): case FontTag('V','O','R','G'):
        case FontTag('H','V','A','R'): case FontTag('V','V','A','R'):
        case FontTag('M','V','A','R'): return FontMetrics;
        case FontTag('f','p','g','m'): case FontTag('p','r','e','p'):
        case FontTag('c','v','t',' '): case FontTag('g','a','s','p'):
        case FontTag('c','v','a','r'): return FontProgram;
        default: return FontOther; // Includes name/layout/unknown tables; never omit.
    }
}
uint32_t FontHeadChecksum(const uint8_t* bytes, const FontTable& head) {
    uint32_t sum = 0;
    for (size_t i = 0; i < head.length; i += 4) {
        uint32_t word = 0;
        for (size_t j = 0; j < 4; ++j) {
            const size_t at = i + j;
            const uint8_t value = at < head.length && !(at >= 8 && at < 12) ? bytes[head.offset + at] : 0;
            word = (word << 8) | value; // Virtual zero padding, no unaligned read.
        }
        sum += word;
    }
    return sum;
}
bool FontContainerEqual(const uint8_t* a, size_t aLength, const FontDirectory& x,
                        const uint8_t* b, size_t bLength, const FontDirectory& y) {
    if (aLength != bLength || x.tables.size() != y.tables.size()) return false;
    size_t headRecord = 0;
    bool headChecksumValid = false;
    for (size_t i = 0; i < x.tables.size(); ++i) {
        const auto& from = x.tables[i]; const auto& to = y.tables[i];
        if (from.tag != to.tag || from.offset != to.offset || from.length != to.length) return false;
        if (from.tag == kHeadTag) {
            headRecord = from.record;
            headChecksumValid = FontU32(a + from.record + 4) == FontHeadChecksum(a, from) &&
                FontU32(b + to.record + 4) == FontHeadChecksum(b, to);
        }
    }
    for (size_t i = 0; i < x.end; ++i) {
        // A modified timestamp can change the head directory checksum. Only
        // independently matching recomputed head checksums get this category.
        if (headChecksumValid && i >= headRecord + 4 && i < headRecord + 8) continue;
        if (a[i] != b[i]) return false;
    }
    auto ordered = x.tables;
    std::sort(ordered.begin(), ordered.end(), [](const FontTable& l, const FontTable& r) { return l.offset < r.offset; });
    size_t end = x.end;
    for (const auto& table : ordered) {
        if (memcmp(a + end, b + end, table.offset - end) != 0) return false;
        end = table.offset + table.length;
    }
    return memcmp(a + end, b + end, aLength - end) == 0; // Includes trailing bytes.
}
NSUInteger ProbeFontFile2(const uint8_t* a, size_t aLength, const uint8_t* b, size_t bLength) {
    FontDirectory x, y;
    if (!ReadFontDirectory(a, aLength, x) || !ReadFontDirectory(b, bLength, y)) return 0;
    NSUInteger facts = FontValid | (aLength == bLength ? FontSameLength : 0);
    bool sameTags = x.tables.size() == y.tables.size();
    size_t i = 0, j = 0;
    while (i < x.tables.size() || j < y.tables.size()) {
        if (j == y.tables.size() || (i < x.tables.size() && x.tables[i].tag < y.tables[j].tag)) {
            sameTags = false; facts |= FontTableGroup(x.tables[i++].tag); continue;
        }
        if (i == x.tables.size() || y.tables[j].tag < x.tables[i].tag) {
            sameTags = false; facts |= FontTableGroup(y.tables[j++].tag); continue;
        }
        const auto& from = x.tables[i++]; const auto& to = y.tables[j++];
        if (from.tag == kHeadTag) {
            if (memcmp(a + from.offset + 8, b + to.offset + 8, 4) != 0) facts |= FontAdjustment;
            if (memcmp(a + from.offset + 28, b + to.offset + 28, 8) != 0) facts |= FontModified;
            if (from.length != to.length) facts |= FontOther;
            for (size_t k = 0; k < std::min(from.length, to.length); ++k) {
                if ((k >= 8 && k < 12) || (k >= 28 && k < 36)) continue;
                if (a[from.offset + k] != b[to.offset + k]) { facts |= FontOther; break; }
            }
        } else if (from.length != to.length || memcmp(a + from.offset, b + to.offset, from.length) != 0) {
            facts |= FontTableGroup(from.tag);
        }
    }
    if (sameTags) facts |= FontSameTags;
    if (!FontContainerEqual(a, aLength, x, b, bLength, y)) facts |= FontContainer;
    return facts;
}
void LogFontProbe(NSUInteger facts) {
    if (!(facts & FontValid)) { NSLog(@"LDUPdf font probe category=fontfile2-directory-unavailable"); return; }
    // Fixed finite vocabulary, at most ten console entries for this selected
    // differing stream. No data-derived formatting or arbitrary table tags.
    const struct { NSUInteger bit; NSString* yes; NSString* no; } labels[] = {
        {FontSameLength, @"fontfile2-length-identical", @"fontfile2-length-different"},
        {FontSameTags, @"fontfile2-tag-set-identical", @"fontfile2-tag-set-different"},
        {FontAdjustment, @"fontfile2-head-checkSumAdjustment-changed", @"fontfile2-head-checkSumAdjustment-identical"},
        {FontModified, @"fontfile2-head-modified-changed", @"fontfile2-head-modified-identical"},
        {FontGlyph, @"fontfile2-glyph-data-changed", @"fontfile2-glyph-data-identical"},
        {FontCmap, @"fontfile2-cmap-data-changed", @"fontfile2-cmap-data-identical"},
        {FontMetrics, @"fontfile2-metrics-data-changed", @"fontfile2-metrics-data-identical"},
        {FontProgram, @"fontfile2-program-data-changed", @"fontfile2-program-data-identical"},
        {FontOther, @"fontfile2-other-table-data-changed", @"fontfile2-other-table-data-identical"},
        {FontContainer, @"fontfile2-container-changed", @"fontfile2-container-identical"}
    };
    for (const auto& label : labels) NSLog(@"LDUPdf font probe category=%@", facts & label.bit ? label.yes : label.no);
}

// Tiny table-directory fixtures, not installable fonts. They exercise the
// parser/classifier itself; only one pass/fail label escapes via the old seam.
bool FontProbeSyntheticCheck() {
    const uint32_t tags[] = {FontTag('c','m','a','p'), FontTag('f','p','g','m'), FontTag('g','l','y','f'),
        kHeadTag, FontTag('h','m','t','x'), FontTag('n','a','m','e')};
    std::vector<uint8_t> base(192, 0);
    auto put = [](std::vector<uint8_t>& v, size_t at, uint32_t value) {
        for (int k = 3; k >= 0; --k) { v[at + size_t(k)] = uint8_t(value); value >>= 8; }
    };
    put(base, 0, 0x00010000); base[5] = 6; base[7] = 64; base[9] = 2; base[11] = 32;
    size_t offset = 108;
    for (size_t i = 0; i < 6; ++i) {
        const size_t record = 12 + i * 16, length = i == 3 ? 54 : 4;
        put(base, record, tags[i]); put(base, record + 8, uint32_t(offset)); put(base, record + 12, uint32_t(length));
        offset += (length + 3) & ~size_t(3);
    }
    constexpr size_t head = 120, headRecord = 60;
    put(base, head, 0x00010000); put(base, head + 12, 0x5f0f3cf5);
    auto headSum = [&](std::vector<uint8_t>& v) {
        put(v, headRecord + 4, FontHeadChecksum(v.data(), FontTable{kHeadTag, headRecord, head, 54}));
    };
    headSum(base);
    const NSUInteger unchanged = FontValid | FontSameLength | FontSameTags;
    auto probe = [&](const std::vector<uint8_t>& v) { return ProbeFontFile2(base.data(), base.size(), v.data(), v.size()); };
    if (probe(base) != unchanged) return false;
    auto changed = base; changed[head + 8] = 1;
    if (probe(changed) != (unchanged | FontAdjustment)) return false;
    changed = base; changed[head + 35] = 1; headSum(changed);
    if (probe(changed) != (unchanged | FontModified)) return false;
    changed[head + 8] = 1;
    if (probe(changed) != (unchanged | FontAdjustment | FontModified)) return false;
    // Exact offsets: created at 20 and unitsPerEm at 18 are never metadata exclusions.
    for (size_t at : {head + 20, head + 18}) {
        changed = base; changed[at] = 1; headSum(changed);
        if (probe(changed) != (unchanged | FontOther)) return false;
    }
    const NSUInteger groups[] = {FontCmap, FontProgram, FontGlyph, FontMetrics, FontOther};
    const size_t payloads[] = {108, 112, 116, 176, 180};
    for (size_t k = 0; k < 5; ++k) {
        changed = base; changed[payloads[k]] = 1;
        if (probe(changed) != (unchanged | groups[k])) return false;
    }
    changed = base; changed[116] = 1; changed[108] = 1; changed[head + 8] = 1;
    if (probe(changed) != (unchanged | FontGlyph | FontCmap | FontAdjustment)) return false;
    // Non-head directory checksum, head checksum inconsistency, padding, tail.
    for (size_t at : {size_t(16), headRecord + 4, head + 54, size_t(191)}) {
        changed = base; changed[at] ^= 1;
        if (probe(changed) != (unchanged | FontContainer)) return false;
    }
    changed = base; changed.push_back(0);
    if (probe(changed) != (FontValid | FontSameTags | FontContainer)) return false;
    changed = base; put(changed, 92, FontTag('z','z','z','z'));
    if (probe(changed) != (FontValid | FontSameLength | FontOther | FontContainer)) return false;
    // Truncated directory, duplicate tag, overlap, unaligned/out-of-range offsets,
    // overflow-length, short/missing/bad head and unsupported SFNT signature.
    changed = base; changed.resize(13); if (probe(changed) != 0) return false;
    changed = base; put(changed, 28, tags[0]); if (probe(changed) != 0) return false;
    for (uint32_t at : {uint32_t(108), uint32_t(109), uint32_t(0xfffffffc)}) {
        changed = base; put(changed, 36, at); if (probe(changed) != 0) return false;
    }
    changed = base; put(changed, 24, 0xffffffff); if (probe(changed) != 0) return false;
    changed = base; put(changed, headRecord + 12, 53); if (probe(changed) != 0) return false;
    changed = base; put(changed, headRecord, FontTag('h','e','a','e')); if (probe(changed) != 0) return false;
    changed = base; changed[head + 12] = 0; if (probe(changed) != 0) return false;
    changed = base; put(changed, 0, FontTag('O','T','T','O')); if (probe(changed) != 0) return false;
    changed = base; changed[4] = 1; if (probe(changed) != 0) return false;
    if (ProbeFontFile2(base.data(), kFontProbeLimit + 1, base.data(), base.size()) != 0) return false;
    return true;
}

struct FontContainerState {
    FontDirectory directory;
    bool readable = false, header = false, directoryOrder = true;
    bool headChecksum = true, tableChecksums = true, wholeChecksum = false;
    bool padding = true, gaps = true, trailing = true, aligned = false, signedFont = false;
    bool validated() const {
        return readable && header && directoryOrder && headChecksum && tableChecksums && wholeChecksum &&
            padding && gaps && trailing && aligned && !signedFont;
    }
};
uint32_t FontBytesChecksum(const uint8_t* bytes, size_t length) {
    uint32_t sum = 0;
    for (size_t i = 0; i < length; i += 4) {
        uint32_t word = 0;
        for (size_t j = 0; j < 4; ++j) word = (word << 8) | (j < length - i ? bytes[i + j] : 0);
        sum += word;
    }
    return sum;
}
bool FontZeroBytes(const uint8_t* bytes, size_t begin, size_t end) {
    for (size_t i = begin; i < end; ++i) if (bytes[i] != 0) return false;
    return true;
}
FontContainerState InspectFontContainer(const uint8_t* bytes, size_t length) {
    FontContainerState state;
    // Read unsorted records for diagnosis only; duplicates/range overlap still
    // fail. A nonascending directory is NEVER a permitted serialization.
    if (!ReadFontDirectory(bytes, length, state.directory, false)) return state;
    state.readable = true;
    const size_t count = state.directory.tables.size();
    size_t power = 1, exponent = 0;
    while (power * 2 <= count) { power *= 2; ++exponent; }
    auto u16 = [&](size_t at) { return (size_t(bytes[at]) << 8) | bytes[at + 1]; };
    state.header = u16(6) == power * 16 && u16(8) == exponent && u16(10) == count * 16 - power * 16;
    state.aligned = length % 4 == 0;
    for (size_t i = 0; i < count; ++i) {
        const auto& table = state.directory.tables[i];
        state.directoryOrder &= table.record == 12 + i * 16;
        // Standard tag syntax, including unknown tags; no table allowlist.
        bool space = false, nonspace = false;
        for (size_t j = 0; j < 4; ++j) {
            const uint8_t c = uint8_t(table.tag >> (24 - j * 8));
            if (c < 0x20 || c > 0x7e || (space && c != 0x20)) state.header = false;
            space |= c == 0x20; nonspace |= c != 0x20;
        }
        state.header &= nonspace && table.length != 0;
        state.signedFont |= table.tag == FontTag('D','S','I','G');
        const uint32_t expected = FontU32(bytes + table.record + 4);
        if (table.tag == kHeadTag) state.headChecksum &= expected == FontHeadChecksum(bytes, table);
        else state.tableChecksums &= expected == FontBytesChecksum(bytes + table.offset, table.length);
    }
    state.wholeChecksum = FontBytesChecksum(bytes, length) == 0xb1b0afba;
    auto ordered = state.directory.tables;
    std::sort(ordered.begin(), ordered.end(), [](const FontTable& a, const FontTable& b) { return a.offset < b.offset; });
    size_t end = state.directory.end;
    for (const auto& table : ordered) {
        state.gaps &= FontZeroBytes(bytes, end, table.offset);
        const size_t rawEnd = table.offset + table.length;
        const size_t paddedEnd = (rawEnd + 3) & ~size_t(3); // Input <= 4 MiB.
        state.padding &= paddedEnd <= length && FontZeroBytes(bytes, rawEnd, std::min(paddedEnd, length));
        end = std::min(paddedEnd, length);
    }
    state.trailing = FontZeroBytes(bytes, end, length);
    return state;
}
bool FontPayloadsExact(const uint8_t* a, const FontContainerState& x, const uint8_t* b, const FontContainerState& y) {
    if (!x.readable || !y.readable || x.directory.tables.size() != y.directory.tables.size()) return false;
    for (size_t i = 0; i < x.directory.tables.size(); ++i) {
        const auto& from = x.directory.tables[i]; const auto& to = y.directory.tables[i];
        if (from.tag != to.tag || from.length != to.length) return false;
        if (from.tag == kHeadTag) {
            // Only the DERIVED adjustment is excluded from this projection.
            // Its independent whole-font validation is mandatory below. Both
            // timestamps and every other head byte remain exactly compared.
            if (memcmp(a + from.offset, b + to.offset, 8) != 0 ||
                memcmp(a + from.offset + 12, b + to.offset + 12, from.length - 12) != 0) return false;
        } else if (memcmp(a + from.offset, b + to.offset, from.length) != 0) return false;
    }
    return true;
}
bool FontZeroSerialization(const uint8_t* a, const FontContainerState& x, const uint8_t* b, const FontContainerState& y) {
    return x.validated() && y.validated() && FontU32(a) == FontU32(b) && FontPayloadsExact(a, x, b, y);
}
// Preservation-only observation. This does NOT certify font/checksum validity:
// every directory checksum and every payload byte (including ALL head bytes)
// must be inherited unchanged. Only offsets/physical placement and zero space
// may differ. Keep this separate from the validated, derived-adjustment rule.
NSUInteger FontExactPreservationFailure(const uint8_t* a, const FontContainerState& x,
                                      const uint8_t* b, const FontContainerState& y) {
    if (!x.readable || !y.readable) return 1;
    if (!x.header || !y.header || !x.directoryOrder || !y.directoryOrder || memcmp(a, b, 12) != 0) return 2;
    if (x.directory.tables.size() != y.directory.tables.size()) return 3;
    for (size_t i = 0; i < x.directory.tables.size(); ++i) {
        const auto& from = x.directory.tables[i]; const auto& to = y.directory.tables[i];
        if (from.tag != to.tag || from.length != to.length) return 3;
    }
    for (size_t i = 0; i < x.directory.tables.size(); ++i) {
        const auto& from = x.directory.tables[i]; const auto& to = y.directory.tables[i];
        if (memcmp(a + from.record + 4, b + to.record + 4, 4) != 0) return 4;
    }
    for (size_t i = 0; i < x.directory.tables.size(); ++i) {
        const auto& from = x.directory.tables[i]; const auto& to = y.directory.tables[i];
        if (memcmp(a + from.offset, b + to.offset, from.length) != 0) return from.tag == kHeadTag ? 5 : 6;
    }
    if (!x.padding || !y.padding) return 7;
    if (!x.gaps || !y.gaps) return 8;
    if (!x.trailing || !y.trailing) return 9;
    if (!x.aligned || !y.aligned) return 10;
    if (x.signedFont || y.signedFont) return 11;
    return 0;
}
NSUInteger DiagnoseFontExactPreservation(const uint8_t* a, const FontContainerState& x,
                                       const uint8_t* b, const FontContainerState& y) {
    const NSUInteger failure = FontExactPreservationFailure(a, x, b, y);
    // Fixed first failure only; no input bytes, values, tags or hashes escape.
    NSString* const labels[] = {@"fontfile2-exact-preservation-proven", @"fontfile2-exact-unreadable",
        @"fontfile2-exact-header", @"fontfile2-exact-tags-lengths", @"fontfile2-exact-checksum-values",
        @"fontfile2-exact-head-bytes", @"fontfile2-exact-table-bytes", @"fontfile2-exact-padding",
        @"fontfile2-exact-gap", @"fontfile2-exact-tail", @"fontfile2-exact-alignment", @"fontfile2-exact-DSIG"};
    NSLog(@"LDUPdf font exact preservation category=%@", labels[failure]);
    return (failure << 16) | (failure == 0 ? NSUInteger(1) << 20 : 0); // NEVER admission.
}
bool FontLayoutEqual(const FontContainerState& x, const FontContainerState& y, bool records) {
    if (x.directory.tables.size() != y.directory.tables.size()) return false;
    for (size_t i = 0; i < x.directory.tables.size(); ++i) {
        const auto& a = x.directory.tables[i]; const auto& b = y.directory.tables[i];
        if (a.tag != b.tag || (records ? a.record != b.record : a.offset != b.offset)) return false;
    }
    return true;
}
bool FontPhysicalOrderEqual(const FontContainerState& x, const FontContainerState& y) {
    auto a = x.directory.tables, b = y.directory.tables;
    auto byOffset = [](const FontTable& l, const FontTable& r) { return l.offset < r.offset; };
    std::sort(a.begin(), a.end(), byOffset); std::sort(b.begin(), b.end(), byOffset);
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); ++i) if (a[i].tag != b[i].tag) return false;
    return true;
}
NSUInteger DiagnoseFontContainer(const uint8_t* a, size_t aLength, const uint8_t* b, size_t bLength) {
    const auto x = InspectFontContainer(a, aLength), y = InspectFontContainer(b, bLength);
    const NSUInteger exactFacts = DiagnoseFontExactPreservation(a, x, b, y);
    if (!x.readable || !y.readable) {
        NSLog(@"LDUPdf font container category=fontfile2-container-unreadable"); return exactFacts | (NSUInteger(1) << 12);
    }
    const struct { bool value; NSString* yes; NSString* no; } labels[] = {
        {x.header && y.header && FontU32(a) == FontU32(b), @"header-valid-identical", @"header-invalid-or-different"},
        {x.directoryOrder && y.directoryOrder, @"directory-order-valid", @"directory-order-invalid"},
        {FontLayoutEqual(x, y, true), @"directory-order-identical", @"directory-order-changed"},
        {FontLayoutEqual(x, y, false), @"table-offsets-identical", @"table-offsets-changed"},
        {FontPhysicalOrderEqual(x, y), @"physical-table-order-identical", @"physical-table-order-changed"},
        {x.headChecksum && y.headChecksum, @"head-checksums-valid", @"head-checksums-invalid"},
        {x.tableChecksums && y.tableChecksums, @"table-checksums-valid", @"table-checksums-invalid"},
        {x.wholeChecksum && y.wholeChecksum, @"wholefont-checksums-valid", @"wholefont-checksums-invalid"},
        {x.aligned && y.aligned, @"font-lengths-aligned", @"font-lengths-unaligned"},
        {x.padding && y.padding, @"alignment-padding-zero-complete", @"alignment-padding-nonzero-or-missing"},
        {x.gaps && y.gaps, @"inter-table-gaps-zero", @"inter-table-gaps-nonzero"},
        {x.trailing && y.trailing, @"trailing-bytes-zero", @"trailing-bytes-nonzero"},
        {!x.signedFont && !y.signedFont, @"embedded-signature-absent", @"embedded-signature-present"},
        {FontPayloadsExact(a, x, b, y), @"complete-payloads-exact-except-derived-adjustment", @"complete-payloads-different"},
        {FontZeroSerialization(a, x, b, y), @"zero-serialization-relation-proven", @"serialization-unexplained"}
    };
    for (const auto& label : labels) NSLog(@"LDUPdf font container category=%@", label.value ? label.yes : label.no);
    // Fixed first-failure code in bits 12-15, in the header's documented order.
    // Both fonts must satisfy each condition; no values or extra entries escape.
    const bool preconditions[] = {
        x.header && y.header && x.directoryOrder && y.directoryOrder && FontU32(a) == FontU32(b),
        x.headChecksum && y.headChecksum,
        x.tableChecksums && y.tableChecksums,
        x.wholeChecksum && y.wholeChecksum,
        x.padding && y.padding,
        x.gaps && y.gaps,
        x.trailing && y.trailing,
        x.aligned && y.aligned,
        !x.signedFont && !y.signedFont,
        FontPayloadsExact(a, x, b, y)
    };
    for (size_t i = 0; i < sizeof(preconditions) / sizeof(preconditions[0]); ++i)
        if (!preconditions[i]) return exactFacts | (NSUInteger(i + 1) << 12);
    return exactFacts | (FontZeroSerialization(a, x, b, y) ? 2048 : 0); // Diagnostic only, NEVER admission.
}

// Container regression inputs are built independently of the inspector. They
// contain nonzero payloads, an odd-sized unknown table, and valid checksums;
// these are directory fixtures, never loaded as executable/installable fonts.
using FontBytes = std::vector<uint8_t>;
void FixturePut(FontBytes& bytes, size_t at, uint32_t value) {
    for (int k = 3; k >= 0; --k) { bytes[at + size_t(k)] = uint8_t(value); value >>= 8; }
}
uint32_t FixtureSum(const FontBytes& bytes, size_t at, size_t length) {
    uint32_t sum = 0;
    for (size_t i = 0; i < length; ++i) sum += uint32_t(bytes[at + i]) << (24 - (i % 4) * 8);
    return sum;
}
void FixtureSeal(FontBytes& bytes) {
    const size_t count = bytes[5]; // Only trusted built-in constants call this.
    size_t head = 0;
    for (size_t i = 0; i < count; ++i) {
        const size_t record = 12 + i * 16;
        if (FontU32(bytes.data() + record) == kHeadTag) head = FontU32(bytes.data() + record + 8);
    }
    if (head) FixturePut(bytes, head + 8, 0);
    for (size_t i = 0; i < count; ++i) {
        const size_t record = 12 + i * 16;
        FixturePut(bytes, record + 4, FixtureSum(bytes, FontU32(bytes.data() + record + 8), FontU32(bytes.data() + record + 12)));
    }
    if (head) FixturePut(bytes, head + 8, 0xb1b0afba - FixtureSum(bytes, 0, bytes.size()));
}
FontBytes ContainerFixture(bool repacked = false) {
    const uint32_t tags[] = {FontTag('c','m','a','p'), FontTag('f','p','g','m'), FontTag('g','l','y','f'),
        kHeadTag, FontTag('h','m','t','x'), FontTag('n','a','m','e'), FontTag('z','z','z','z')};
    const size_t lengths[] = {5, 3, 7, 54, 4, 6, 5};
    const size_t order[] = {6, 2, 0, 4, 3, 1, 5};
    FontBytes bytes(repacked ? 268 : 220, 0);
    FixturePut(bytes, 0, 0x00010000); bytes[5] = 7; bytes[7] = 64; bytes[9] = 2; bytes[11] = 48;
    size_t offset = repacked ? 140 : 124;
    for (size_t slot = 0; slot < 7; ++slot) {
        const size_t i = repacked ? order[slot] : slot, record = 12 + i * 16;
        FixturePut(bytes, record, tags[i]); FixturePut(bytes, record + 8, uint32_t(offset));
        FixturePut(bytes, record + 12, uint32_t(lengths[i]));
        for (size_t j = 0; j < lengths[i]; ++j) bytes[offset + j] = uint8_t(16 * (i + 1) + j);
        if (i == 3) {
            std::fill(bytes.begin() + offset, bytes.begin() + offset + lengths[i], 0);
            FixturePut(bytes, offset, 0x00010000); FixturePut(bytes, offset + 12, 0x5f0f3cf5);
            bytes[offset + 18] = 4; // unitsPerEm = 1024; retained exactly.
        }
        offset += (lengths[i] + 3) & ~size_t(3);
        if (repacked && slot == 2) offset += 12;
    }
    FixtureSeal(bytes);
    return bytes;
}
NSArray<NSArray*>* FontContainerRegressionCases() {
    NSMutableArray<NSArray*>* cases = [NSMutableArray array];
    const auto base = ContainerFixture();
    auto add = [&](const FontBytes& changed, bool expected) {
        [cases addObject:@[[NSData dataWithBytes:base.data() length:base.size()],
            [NSData dataWithBytes:changed.data() length:changed.size()], @(expected)]];
    };
    // Five independent positive relations: physical order + offsets + zero
    // gaps, zero trailing extension, zero trailing removal, and isolated moves.
    auto changed = ContainerFixture(true); add(changed, true);
    changed = base; changed.resize(236, 0); FixtureSeal(changed); add(changed, true);
    changed = base; changed.resize(228, 0); FixtureSeal(changed);
    [cases addObject:@[[NSData dataWithBytes:changed.data() length:changed.size()],
        [NSData dataWithBytes:base.data() length:base.size()], @YES]];
    changed = base; changed.resize(232, 0);
    std::copy(base.begin() + 212, base.begin() + 217, changed.begin() + 224);
    std::fill(changed.begin() + 212, changed.begin() + 217, 0);
    FixturePut(changed, 116, 224); FixtureSeal(changed); add(changed, true);
    changed = base; changed.insert(changed.begin() + 124, 8, 0);
    for (size_t i = 0; i < 7; ++i) FixturePut(changed, 20 + i * 16, FontU32(base.data() + 20 + i * 16) + 8);
    FixtureSeal(changed); add(changed, true);
    // Modified payload in EACH table, including a non-adjustment head field
    // and the unknown table. Checksums are repaired so
    // these negatives cannot pass merely because checksum checking is absent.
    for (size_t i = 0; i < 7; ++i) {
        changed = ContainerFixture(true);
        const size_t at = FontU32(changed.data() + 20 + i * 16);
        changed[at + (i == 3 ? 20 : 0)] ^= 1; FixtureSeal(changed); add(changed, false);
    }
    for (size_t at : {size_t(18), size_t(28), size_t(35), size_t(53)}) {
        changed = ContainerFixture(true); changed[FontU32(changed.data() + 68) + at] ^= 1;
        FixtureSeal(changed); add(changed, false);
    }
    // Missing/added unknown table, same-tag length change, even when all
    // remaining table and whole-font checksums are independently consistent.
    changed = base; changed[5] = 6; changed[11] = 32;
    std::fill(changed.begin() + 108, changed.begin() + 124, 0);
    std::fill(changed.begin() + 212, changed.end(), 0); FixtureSeal(changed); add(changed, false);
    [cases addObject:@[[NSData dataWithBytes:changed.data() length:changed.size()],
        [NSData dataWithBytes:base.data() length:base.size()], @NO]];
    changed = ContainerFixture(true); FixturePut(changed, 120, 4);
    changed[FontU32(changed.data() + 116) + 4] = 0; FixtureSeal(changed); add(changed, false);
    // Nonzero alignment padding, inter-table gap, and trailing bytes. Seal
    // after injecting them: a valid whole-font sum must not hide opaque bytes.
    for (size_t kind = 0; kind < 3; ++kind) {
        changed = ContainerFixture(true);
        const size_t at = kind == 0 ? FontU32(changed.data() + 68) + 54 : (kind == 1 ? 124 : changed.size() - 1);
        changed[at] = 1; FixtureSeal(changed); add(changed, false);
    }
    // Corrupt each checksum class; repair whole-font adjustment in the first
    // two cases to prove table/head checking is an independent requirement.
    for (size_t record : {size_t(12), size_t(60)}) {
        changed = ContainerFixture(true); changed[record + 4] ^= 1;
        const size_t head = FontU32(changed.data() + 68); FixturePut(changed, head + 8, 0);
        FixturePut(changed, head + 8, 0xb1b0afba - FixtureSum(changed, 0, changed.size())); add(changed, false);
    }
    changed = ContainerFixture(true); changed[FontU32(changed.data() + 68) + 8] ^= 1; add(changed, false);
    // Malformed: hints, duplicate/unsorted directory, overlap, unaligned/range/
    // overflow offsets, directory intrusion, short head, missing final padding,
    // truncated directory, unsupported container, and excessive table count.
    changed = base; changed[7] ^= 1; FixtureSeal(changed); add(changed, false);
    changed = base; FixturePut(changed, 28, FontU32(base.data() + 12)); add(changed, false);
    changed = base; std::swap_ranges(changed.begin() + 12, changed.begin() + 28, changed.begin() + 28);
    FixtureSeal(changed); add(changed, false);
    for (uint32_t offset : {uint32_t(124), uint32_t(125), uint32_t(0xfffffffc), uint32_t(12)}) {
        changed = base; FixturePut(changed, 36, offset); add(changed, false);
    }
    changed = base; FixturePut(changed, 24, 0xffffffff); add(changed, false);
    changed = base; FixturePut(changed, 72, 53); add(changed, false);
    changed = base; changed.resize(217); FixtureSeal(changed); add(changed, false);
    changed = base; changed.resize(13); add(changed, false);
    changed = base; FixturePut(changed, 0, FontTag('O','T','T','O')); add(changed, false);
    changed = base; changed[4] = 1; add(changed, false);
    // The same opaque nonzero tail on BOTH sides is still unexplained data.
    auto opaqueBefore = base, opaqueAfter = ContainerFixture(true);
    opaqueBefore.back() = 1; opaqueAfter.back() = 1; FixtureSeal(opaqueBefore); FixtureSeal(opaqueAfter);
    [cases addObject:@[[NSData dataWithBytes:opaqueBefore.data() length:opaqueBefore.size()],
        [NSData dataWithBytes:opaqueAfter.data() length:opaqueAfter.size()], @NO]];
    // A font signature may bind serialization. Preserve its bytes, but never
    // infer preservation of its validity from table-payload equality.
    auto signature = [](FontBytes bytes) {
        FixturePut(bytes, 108, FontTag('D','S','I','G'));
        std::rotate(bytes.begin() + 12, bytes.begin() + 108, bytes.begin() + 124);
        FixtureSeal(bytes); return bytes;
    };
    const auto signedBefore = signature(base), signedAfter = signature(ContainerFixture(true));
    [cases addObject:@[[NSData dataWithBytes:signedBefore.data() length:signedBefore.size()],
        [NSData dataWithBytes:signedAfter.data() length:signedAfter.size()], @NO]];
    return cases;
}
bool FontContainerClassificationSyntheticCheck() {
    const auto base = ContainerFixture();
    // Independently calculated known values exercise short-word padding and
    // the special head checksum, rather than trusting the fixture sealer alone.
    if (FontU32(base.data() + 16) != 0x24111213 || FontU32(base.data() + 64) != 0x5f1040f5 ||
        FontU32(base.data() + 112) != 0xe4717273) return false;
    NSArray<NSArray*>* cases = FontContainerRegressionCases();
    if (cases.count != 40) return false;
    for (NSArray* item in cases) {
        NSData* a = item[0]; NSData* b = item[1];
        const auto left = static_cast<const uint8_t*>(a.bytes), right = static_cast<const uint8_t*>(b.bytes);
        const auto x = InspectFontContainer(left, a.length), y = InspectFontContainer(right, b.length);
        const bool expected = [item[2] boolValue];
        if (FontZeroSerialization(left, x, right, y) != expected ||
            FontZeroSerialization(right, y, left, x) != expected) return false;
    }
    // Ensure opaque/checksum subcategories discriminate even with a repaired
    // whole-font adjustment. These run only through the parent's native seam.
    for (size_t index : {size_t(19), size_t(20), size_t(21), size_t(22), size_t(23), size_t(24), size_t(27)}) {
        NSData* bytes = cases[index][1];
        const auto state = InspectFontContainer(static_cast<const uint8_t*>(bytes.bytes), bytes.length);
        if (!state.readable || (index != 24 && !state.wholeChecksum)) return false;
        if ((index == 19 && state.padding) || (index == 20 && state.gaps) || (index == 21 && state.trailing) ||
            (index == 22 && state.tableChecksums) || (index == 23 && state.headChecksum) ||
            (index == 24 && state.wholeChecksum) || (index == 27 && state.directoryOrder)) return false;
    }
    return true;
}
bool FontExactPreservationSyntheticCheck() {
    auto base = ContainerFixture(), repacked = ContainerFixture(true);
    // Identical inherited-invalid directory checksums and complete head bytes.
    // Deliberately do NOT reseal either font after this corruption/copy.
    base[64] ^= 1; // Head directory checksum, fixed built-in record.
    const size_t head = FontU32(base.data() + 68), movedHead = FontU32(repacked.data() + 68);
    for (size_t i = 0; i < 7; ++i) {
        const size_t record = 12 + i * 16;
        std::copy_n(base.begin() + record + 4, 4, repacked.begin() + record + 4);
    }
    std::copy_n(base.begin() + head, 54, repacked.begin() + movedHead);
    const auto original = InspectFontContainer(base.data(), base.size());
    const auto relocated = InspectFontContainer(repacked.data(), repacked.size());
    if (original.headChecksum || relocated.headChecksum ||
        FontZeroSerialization(base.data(), original, repacked.data(), relocated)) return false;
    auto check = [&](const FontBytes& a, const FontBytes& b, NSUInteger expected) {
        const auto x = InspectFontContainer(a.data(), a.size()), y = InspectFontContainer(b.data(), b.size());
        return FontExactPreservationFailure(a.data(), x, b.data(), y) == expected &&
            FontExactPreservationFailure(b.data(), y, a.data(), x) == expected;
    };
    if (!check(base, repacked, 0)) return false;
    auto changed = base; changed.resize(changed.size() + 4, 0);
    if (!check(base, changed, 0)) return false;
    // Every checksum field, every complete table byte (including adjustment,
    // timestamps and unknown tables) and each header byte remains significant.
    for (size_t i = 0; i < 7; ++i) {
        const size_t record = 12 + i * 16, offset = FontU32(repacked.data() + record + 8);
        const size_t length = FontU32(repacked.data() + record + 12);
        for (size_t j = 0; j < 4; ++j) {
            changed = repacked; changed[record + 4 + j] ^= 1;
            if (!check(base, changed, 4)) return false;
        }
        for (size_t j = 0; j < length; ++j) {
            changed = repacked; changed[offset + j] ^= 1;
            // Head version/magic changes are unsupported before byte comparison.
            const bool unsupported = i == 3 && (j < 4 || (j >= 12 && j < 16));
            if (!check(base, changed, unsupported ? 1 : i == 3 ? 5 : 6)) return false;
        }
    }
    for (size_t j = 0; j < 12; ++j) {
        changed = repacked; changed[j] ^= 1;
        if (check(base, changed, 0)) return false;
    }
    for (const auto& item : {std::pair<size_t, NSUInteger>{145, 7}, {124, 8}, {267, 9}}) {
        changed = repacked; changed[item.first] = 1;
        if (!check(base, changed, item.second)) return false;
    }
    auto opaque = base; opaque.resize(opaque.size() + 4, 0); opaque.back() = 1;
    changed = repacked; changed.resize(changed.size() + 4, 0); changed.back() = 1;
    if (!check(opaque, changed, 9)) return false; // Matching unknown bytes still refuse.
    changed = repacked; changed.push_back(0);
    if (!check(base, changed, 10)) return false;
    changed = repacked; FixturePut(changed, 120, 6); // Unknown table length.
    if (!check(base, changed, 3)) return false;
    auto signature = [](FontBytes bytes) {
        FixturePut(bytes, 108, FontTag('D','S','I','G'));
        std::rotate(bytes.begin() + 12, bytes.begin() + 108, bytes.begin() + 124);
        return bytes; // Still inherited-invalid; never reseal.
    };
    if (!check(signature(base), signature(repacked), 11)) return false;
    return true;
}
#endif

bool StreamKeyPresent(CGPDFDictionaryRef dictionary, const char* key) {
    struct KeySearch { const char* key; bool found; } search{key, false};
    CGPDFDictionaryApplyFunction(dictionary, [](const char* candidate, CGPDFObjectRef, void* context) {
        auto& search = *static_cast<KeySearch*>(context);
        if (candidate && strcmp(candidate, search.key) == 0) search.found = true;
    }, &search);
    return search.found;
}

// ISO 32000-2 §7.3.8.1: the end-of-line marker before `endstream` is a
// delimiter, not stream data. When the required /Length is absent, CoreGraphics
// recovers the data up to `endstream` and retains that marker; PDFium excludes it
// and its full save then declares /Length. Remove the marker only for an
// unfiltered embedded font program whose own /Length1 independently fixes the
// program extent, with exactly one EOL marker (LF, CR or CRLF) beyond it.
// Declared lengths, filters, Type 1/CFF programs, any other trailing byte or
// any other length relation remain byte-exact. Inherent ambiguity: a malformed
// input whose /Length1 understates its program by one EOL-valued byte, with no
// delimiter, reads identically under /Length1, §7.3.8.1 and PDFium recovery.
NSData* DelimitUndeclaredLengthFontProgram(CGPDFDictionaryRef dictionary, CGPDFDataFormat format, NSData* decoded) {
    if (!dictionary || format != CGPDFDataFormatRaw) return decoded;
    for (const char* key : {"Length", "Filter", "DecodeParms", "Length2", "Length3", "Subtype"})
        if (StreamKeyPresent(dictionary, key)) return decoded;
    CGPDFObjectRef declared = nullptr; CGPDFInteger program = 0;
    if (!CGPDFDictionaryGetObject(dictionary, "Length1", &declared) ||
        CGPDFObjectGetType(declared) != kCGPDFObjectTypeInteger ||
        !CGPDFObjectGetValue(declared, kCGPDFObjectTypeInteger, &program) || program <= 0) return decoded;
    const size_t extent = static_cast<size_t>(program), length = decoded.length;
    const uint8_t* bytes = static_cast<const uint8_t*>(decoded.bytes);
    const bool marker = (length == extent + 1 && (bytes[extent] == '\n' || bytes[extent] == '\r')) ||
        (length == extent + 2 && bytes[extent] == '\r' && bytes[extent + 1] == '\n');
    return marker ? [decoded subdataWithRange:NSMakeRange(0, extent)] : decoded;
}

// Independent CoreGraphics graph inspection. No PDFium self-reopen can certify
// these values. Bounded traversal rejects cycles/unknowns instead of dropping them.
struct CGInventory {
    enum class Mode { legacy, reader, protectionApply };
    enum class DictionaryKind { regular, stream, pageContent };
    size_t nodes = 0, bytes = 0;
    Mode mode;
    std::map<CGPDFDictionaryRef, NSInteger> outlineIDs;
    std::set<const void*> active;
    std::map<CGPDFDictionaryRef, size_t> pages;
    explicit CGInventory(Mode mode) : mode(mode) {}
    bool isApply() const { return mode == Mode::protectionApply; }
    void budget(size_t n = 0) {
        if (++nodes > 100000 || n > kOutputLimit - bytes) StageFail(2);
        bytes += n;
    }
    void checkSkippedStreamValue(const std::string& key, CGPDFObjectRef value) {
        budget(key.size());
        if (!value) StageFail(LDUPdfApplyInventoryErrorUnverifiedRelationship);
        const auto type = CGPDFObjectGetType(value);
        const auto scalar = key == "Filter" ? kCGPDFObjectTypeName : kCGPDFObjectTypeNull;
        if (key == "Length" ? type == kCGPDFObjectTypeInteger : type == scalar) return;
        CGPDFArrayRef array = nullptr;
        if (key == "Length" || type != kCGPDFObjectTypeArray ||
            !CGPDFObjectGetValue(value, kCGPDFObjectTypeArray, &array) || !array ||
            CGPDFArrayGetCount(array) > 10000) StageFail(LDUPdfApplyInventoryErrorUnverifiedRelationship);
        for (size_t index = 0, count = CGPDFArrayGetCount(array); index < count; ++index) {
            budget();
            CGPDFObjectRef item = nullptr;
            if (!CGPDFArrayGetObject(array, index, &item) || !item || CGPDFObjectGetType(item) != scalar)
                StageFail(LDUPdfApplyInventoryErrorUnverifiedRelationship);
        }
    }
    id object(CGPDFObjectRef value, unsigned depth = 0);
    id dictionary(CGPDFDictionaryRef dictionary, unsigned depth, DictionaryKind kind = DictionaryKind::regular) {
        if (!dictionary || depth > 32) StageFail(5);
        auto page = pages.find(dictionary);
        if (page != pages.end() && (!isApply() || kind == DictionaryKind::regular))
            return @[@"page", @(page->second)];
        if (!active.insert(dictionary).second) StageFail(5);
        struct Values { std::vector<std::pair<std::string, CGPDFObjectRef>> values; bool failed = false; } values;
        CGPDFDictionaryApplyFunction(dictionary, [](const char* key, CGPDFObjectRef value, void* context) {
            auto& v = *static_cast<Values*>(context);
            // No exception may cross a CoreGraphics callback.
            try { if (!key || v.values.size() >= 10000) { v.failed = true; return; }
                v.values.emplace_back(key, value);
            } catch (...) { v.failed = true; }
        }, &values);
        if (values.failed) StageFail(2);
        std::sort(values.values.begin(), values.values.end(), [](auto& a, auto& b) { return a.first < b.first; });
        NSMutableArray* result = [NSMutableArray array];
        for (auto& entry : values.values) {
            if (kind != DictionaryKind::regular &&
                (entry.first == "Length" || entry.first == "Filter" || entry.first == "DecodeParms")) {
                if (isApply()) checkSkippedStreamValue(entry.first, entry.second);
                continue;
            }
            if (isApply() && (entry.first == "Parent" || kind == DictionaryKind::pageContent))
                StageFail(LDUPdfApplyInventoryErrorUnverifiedRelationship);
            budget(entry.first.size());
            NSString* key = [[NSString alloc] initWithBytes:entry.first.data() length:entry.first.size() encoding:NSUTF8StringEncoding];
            if (!key) StageFail(5);
            // Legacy inventory represents Parent by presence. Forward Kids/Fields
            // retain their hierarchy, and page references retain their ordinals.
            id item;
            auto outline = outlineIDs.find(dictionary);
            const bool link = entry.first == "Parent" || entry.first == "Prev" || entry.first == "Next" ||
                entry.first == "First" || entry.first == "Last";
            if (mode == Mode::reader && outline != outlineIDs.end() && link) {
                CGPDFDictionaryRef target = nullptr;
                if (!CGPDFObjectGetValue(entry.second, kCGPDFObjectTypeDictionary, &target) || !outlineIDs.count(target)) StageFail(5);
                item = @[@"outline-link", @(outlineIDs.at(target))];
            } else if (mode == Mode::legacy && entry.first == "Parent") item = @[@"parent"];
            else item = object(entry.second, depth + 1);
            [result addObject:@[key, item]];
        }
        active.erase(dictionary);
        return @[@"dictionary", result];
    }
};

id CGInventory::object(CGPDFObjectRef value, unsigned depth) {
    budget();
    if (!value || depth > 32) StageFail(5);
    switch (CGPDFObjectGetType(value)) {
        case kCGPDFObjectTypeNull: return @[@"null"];
        case kCGPDFObjectTypeBoolean: {
            CGPDFBoolean v; if (!CGPDFObjectGetValue(value, kCGPDFObjectTypeBoolean, &v)) StageFail(4);
            return @[@"boolean", @(v)];
        }
        case kCGPDFObjectTypeInteger: {
            CGPDFInteger v; if (!CGPDFObjectGetValue(value, kCGPDFObjectTypeInteger, &v)) StageFail(4);
            // PDF numeric spelling/type may change without changing its value.
            return @[@"number", @(v)];
        }
        case kCGPDFObjectTypeReal: {
            CGPDFReal v; if (!CGPDFObjectGetValue(value, kCGPDFObjectTypeReal, &v) || !std::isfinite(v)) StageFail(4);
            return @[@"number", @(v)];
        }
        case kCGPDFObjectTypeName: {
            const char* v; if (!CGPDFObjectGetValue(value, kCGPDFObjectTypeName, &v) || !v) StageFail(4);
            budget(strlen(v)); NSString* name = [NSString stringWithUTF8String:v]; if (!name) StageFail(5);
            return @[@"name", name];
        }
        case kCGPDFObjectTypeString: {
            CGPDFStringRef v; if (!CGPDFObjectGetValue(value, kCGPDFObjectTypeString, &v)) StageFail(4);
            size_t length = CGPDFStringGetLength(v); budget(length);
            NSData* bytes = [NSData dataWithBytes:CGPDFStringGetBytePtr(v) length:length];
            return @[@"string", [bytes base64EncodedStringWithOptions:0]];
        }
        case kCGPDFObjectTypeArray: {
            CGPDFArrayRef v; if (!CGPDFObjectGetValue(value, kCGPDFObjectTypeArray, &v)) StageFail(4);
            size_t count = CGPDFArrayGetCount(v); if (count > 10000 || !active.insert(v).second) StageFail(5);
            NSMutableArray* items = [NSMutableArray array];
            for (size_t i = 0; i < count; ++i) { CGPDFObjectRef item;
                if (!CGPDFArrayGetObject(v, i, &item)) StageFail(4);
                [items addObject:object(item, depth + 1)];
            }
            active.erase(v); return @[@"array", items];
        }
        case kCGPDFObjectTypeDictionary: {
            CGPDFDictionaryRef v; if (!CGPDFObjectGetValue(value, kCGPDFObjectTypeDictionary, &v)) StageFail(4);
            return dictionary(v, depth + 1);
        }
        case kCGPDFObjectTypeStream: {
            CGPDFStreamRef stream; if (!CGPDFObjectGetValue(value, kCGPDFObjectTypeStream, &stream)) StageFail(4);
            auto properties = CGPDFStreamGetDictionary(stream);
            id checked = isApply() ? dictionary(properties, depth + 1, DictionaryKind::stream) : nil;
            CGPDFDataFormat format; CFDataRef data = CGPDFStreamCopyData(stream, &format);
            if (!data) StageFail(5);
            NSData* decoded = DelimitUndeclaredLengthFontProgram(properties, format, CFBridgingRelease(data));
            budget(decoded.length);
            // Decode success alone does not prove image semantics; retain format.
            return @[@"stream", checked ?: dictionary(properties, depth + 1, DictionaryKind::stream),
                @(format), [decoded base64EncodedStringWithOptions:0]];
        }
    }
    StageFail(5);
}

class CGDocumentOwner {
    CGDataProviderRef provider_ = nullptr;
    CGPDFDocumentRef document_ = nullptr;
public:
    CGDocumentOwner(NSData* data, NSString* password) {
        provider_ = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
        if (!provider_) StageFail(2);
        document_ = CGPDFDocumentCreateWithProvider(provider_);
        if (!document_) { CGDataProviderRelease(provider_); provider_ = nullptr; StageFail(1); }
        if (CGPDFDocumentIsEncrypted(document_) && !CGPDFDocumentIsUnlocked(document_)) {
            if (!password || !CGPDFDocumentUnlockWithPassword(document_, password.UTF8String)) {
                CGPDFDocumentRelease(document_); CGDataProviderRelease(provider_); document_ = nullptr; provider_ = nullptr;
                StageFail(password ? 7 : 6);
            }
        }
    }
    ~CGDocumentOwner() { if (document_) CGPDFDocumentRelease(document_); if (provider_) CGDataProviderRelease(provider_); }
    CGPDFDocumentRef get() const { return document_; }
};

// Dictionary key presence must not be inferred from successful resolution:
// a dangling indirect DocMDP reference is still present and must fail closed.
bool SignatureKeyPresent(CGPDFDictionaryRef dictionary, const char* key) {
    struct KeySearch { const char* key; bool found; } search{key, false};
    CGPDFDictionaryApplyFunction(dictionary, [](const char* candidate, CGPDFObjectRef, void* context) {
        auto& search = *static_cast<KeySearch*>(context);
        if (candidate && strcmp(candidate, search.key) == 0) search.found = true;
    }, &search);
    return search.found;
}

void SignatureFields(CGPDFArrayRef fields, NSMutableArray<NSNumber*>* policies, unsigned depth,
                     std::set<CGPDFDictionaryRef>& seen,
                     std::vector<std::pair<CGPDFDictionaryRef, unsigned>>& signatures,
                     std::vector<int>& slots) {
    if (!fields || depth > 32 || CGPDFArrayGetCount(fields) > 10000) StageFail(5);
    for (size_t i = 0; i < CGPDFArrayGetCount(fields); ++i) {
        CGPDFDictionaryRef field;
        if (!CGPDFArrayGetDictionary(fields, i, &field) || !seen.insert(field).second) StageFail(5);
        const char* type = nullptr;
        if (SignatureKeyPresent(field, "FT") && !CGPDFDictionaryGetName(field, "FT", &type)) StageFail(5);
        CGPDFDictionaryRef value = nullptr;
        const bool hasValue = SignatureKeyPresent(field, "V");
        if (hasValue && type && strcmp(type, "Sig") == 0 && !CGPDFDictionaryGetDictionary(field, "V", &value)) StageFail(5);
        if (type && strcmp(type, "Sig") == 0 && !hasValue) {
            // Absence only. Null, wrong-type and dangling V were refused above.
            slots.push_back(-1);
            if (slots.size() > 64) StageFail(2);
        }
        if (CGPDFDictionaryGetDictionary(field, "V", &value)) {
            const char* valueType = nullptr; CGPDFDictionaryGetName(value, "Type", &valueType);
            if ((type && strcmp(type, "Sig") == 0) || (valueType && strcmp(valueType, "Sig") == 0)) {
                CGPDFObjectRef reference = nullptr;
                unsigned permission = 0;
                if (SignatureKeyPresent(value, "Reference")) {
                    if (!CGPDFDictionaryGetObject(value, "Reference", &reference)) StageFail(5);
                    CGPDFArrayRef refs;
                    if (!CGPDFObjectGetValue(reference, kCGPDFObjectTypeArray, &refs) || CGPDFArrayGetCount(refs) == 0 || CGPDFArrayGetCount(refs) > 8) StageFail(5);
                    for (size_t j = 0; j < CGPDFArrayGetCount(refs); ++j) {
                        CGPDFDictionaryRef ref, params; const char* method;
                        CGPDFInteger p;
                        if (!CGPDFArrayGetDictionary(refs, j, &ref) || !CGPDFDictionaryGetName(ref, "TransformMethod", &method) ||
                            strcmp(method, "DocMDP") != 0 || permission != 0 ||
                            !CGPDFDictionaryGetDictionary(ref, "TransformParams", &params) ||
                            !CGPDFDictionaryGetInteger(params, "P", &p) || p < 1 || p > 3) StageFail(5);
                        permission = static_cast<unsigned>(p);
                    }
                }
                for (const auto& known : signatures) if (known.first == value) StageFail(5);
                signatures.emplace_back(value, permission);
                [policies addObject:@(permission)];
                slots.push_back(static_cast<int>(permission));
                if (slots.size() > 64) StageFail(2);
                if (policies.count > 64) StageFail(2);
            }
        }
        CGPDFArrayRef kids = nullptr;
        if (SignatureKeyPresent(field, "Kids")) {
            if (!CGPDFDictionaryGetArray(field, "Kids", &kids)) StageFail(5);
            SignatureFields(kids, policies, depth + 1, seen, signatures, slots);
        }
    }
}

struct SignaturePolicies {
    NSArray<NSNumber*>* populated;
    std::vector<int> slots; // -1: independently absent V; 0...3: populated V policy.
};
SignaturePolicies IndependentSignaturePolicies(NSData* bytes, NSString* password) {
    CGDocumentOwner document(bytes, password);
    CGPDFDictionaryRef catalog = CGPDFDocumentGetCatalog(document.get());
    if (!catalog) StageFail(4);
    NSMutableArray<NSNumber*>* policies = [NSMutableArray array];
    std::vector<std::pair<CGPDFDictionaryRef, unsigned>> signatures;
    std::vector<int> slots;
    CGPDFObjectRef formObject = nullptr;
    if (SignatureKeyPresent(catalog, "AcroForm")) {
        CGPDFDictionaryRef form; CGPDFArrayRef fields;
        if (!CGPDFDictionaryGetObject(catalog, "AcroForm", &formObject) ||
            !CGPDFObjectGetValue(formObject, kCGPDFObjectTypeDictionary, &form) || !CGPDFDictionaryGetArray(form, "Fields", &fields)) StageFail(5);
        std::set<CGPDFDictionaryRef> seen; SignatureFields(fields, policies, 0, seen, signatures, slots);
    }
    CGPDFDictionaryRef certifying = nullptr;
    bool catalogMDP = false;
    if (SignatureKeyPresent(catalog, "Perms")) {
        CGPDFDictionaryRef perms = nullptr;
        if (!CGPDFDictionaryGetDictionary(catalog, "Perms", &perms)) StageFail(5);
        catalogMDP = SignatureKeyPresent(perms, "DocMDP");
        if (catalogMDP && !CGPDFDictionaryGetDictionary(perms, "DocMDP", &certifying)) StageFail(5);
    }
    unsigned certifications = 0;
    bool matched = false;
    for (const auto& signature : signatures) {
        if (signature.second != 0) {
            ++certifications;
            if (catalogMDP && signature.first == certifying) matched = true;
            else StageFail(5);
        } else if (catalogMDP && signature.first == certifying) StageFail(5);
    }
    // Certifying transforms and the catalog must describe exactly the same one
    // signature in AcroForm. Orphans/malformed/unresolved/mismatched references
    // never become the "independently absent" case consumed by StageFacts.
    if (catalogMDP ? (!matched || certifications != 1) : certifications != 0) StageFail(5);
    return {policies, std::move(slots)};
}

NSDictionary* StageFacts(NativeContext& native, FPDF_DOCUMENT document, const SignaturePolicies& independent) {
    GuardContent(native, document);
    const int count = native.Call([&] { return FPDF_GetPageCount(document); });
    const int security = native.Call([&] { return FPDF_GetSecurityHandlerRevision(document); });
    const unsigned long flags = native.Call([&] { return FPDF_GetDocUserPermissions(document); });
    const int signatures = native.Call([&] { return FPDF_GetSignatureCount(document); });
    if (count < 1 || count > 1000 || signatures < 0 || signatures > 64 || independent.slots.size() != static_cast<size_t>(signatures) ||
        !(security == -1 || (security >= 2 && security <= 6))) StageFail(4);
    NSMutableArray* mdp = [NSMutableArray array];
    for (int index = 0; index < signatures; ++index) {
        FPDF_SIGNATURE signature = native.Call([&] { return FPDF_GetSignatureObject(document, index); });
        if (!signature) StageFail(4);
        const unsigned actual = native.Call([&] { return FPDFSignatureObj_GetDocMDPPermission(signature); });
        const int expected = independent.slots[static_cast<size_t>(index)];
        if (expected < 0) {
            // Reconcile the actual pinned API's field count/object, without
            // turning an empty slot into a certificate or suppressing bad V.
            if (actual != 0 || native.Call([&] { return FPDFSignatureObj_GetContents(signature, nullptr, 0); }) != 0 ||
                native.Call([&] { return FPDFSignatureObj_GetByteRange(signature, nullptr, 0); }) != 0) StageFail(4);
            continue;
        }
        if (actual != static_cast<unsigned>(expected)) StageFail(4);
        [mdp addObject:@(actual)];
    }
    if (mdp.count != independent.populated.count) StageFail(4);
    return @{ @"pageCount": @(count), @"securityRevision": @(security), @"authoredPermissions": @(static_cast<uint32_t>(flags)),
              @"signatureCount": @(independent.populated.count), @"certificationPermissions": mdp };
}

id RunStage(NSData* data, NSString* password, NSDictionary* expected, NSArray<NSNumber*>* indices, bool rewrite
#if DEBUG
            , void (NS_NOESCAPE ^entered)(void) = nil, NSString* editProbeMode = nil,
            NSData* selectedAppearance = nil, NSNumber* selectedPage = nil
#endif
            , NSDictionary* textInvocation = nil, BOOL (NS_NOESCAPE ^textCheckpoint)(void) = nil,
            NSDictionary* imagePacket = nil, NSDictionary* presentationPlan = nil, bool presentationInspect = false,
            NSDictionary* selectedAuthoring = nil, BOOL (NS_NOESCAPE ^imageCheckpoint)(void) = nil
#if DEBUG
            , NSInteger qualificationRawLoss = 0
#endif
            , BOOL (NS_NOESCAPE ^presentationCheckpoint)(void) = nil
#if DEBUG
            , NSInteger presentationRawLoss = 0
#endif
            , NSArray<LDUPdfPageInput*>* pageInputs = nil, NSArray<LDUPdfPagePlan*>* pagePlans = nil,
            BOOL (NS_NOESCAPE ^pageCheckpoint)(void) = nil, bool pageConservation = false
) {
    if (data.length == 0 || data.length > kInputLimit || (password && ([password lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 1024 ||
        [password rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location != NSNotFound))) StageFail(2);
    // Exactly one new operation, with the legacy positional prefix unchanged.
    const unsigned editingModes = (textInvocation ? 1u : 0u) + (imagePacket ? 1u : 0u)
        + (presentationPlan ? 1u : 0u) + (presentationInspect ? 1u : 0u) + (selectedAuthoring ? 1u : 0u) + (pageInputs ? 1u : 0u);
    if ((pageConservation && !pageInputs) || (pageInputs != nil) != (pagePlans != nil) || (pageInputs != nil) != (pageCheckpoint != nil)
        || (pageInputs && (rewrite || password || expected || indices || pageInputs.count == 0 || pageInputs.count > 8
            || ![pageInputs[0].bytes isEqual:data]))) StageFail(5);
    if (editingModes > 1 || (((textInvocation != nil) || (selectedAuthoring != nil)) != (textCheckpoint != nil)) ||
        (imagePacket && !rewrite) || (presentationPlan && !rewrite) || (presentationInspect && rewrite) || (selectedAuthoring && rewrite) || (imageCheckpoint && !imagePacket) || (presentationCheckpoint && !presentationPlan)) StageFail(5);
#if DEBUG
    if(presentationRawLoss && (!presentationPlan || !presentationCheckpoint || presentationRawLoss<1 || presentationRawLoss>4)) StageFail(5);
    if (qualificationRawLoss && (!rewrite ||
        !((textInvocation && qualificationRawLoss >= 1 && qualificationRawLoss <= 10) || (imagePacket && qualificationRawLoss == 6)))) StageFail(5);
    if (editingModes && (editProbeMode || selectedAppearance || selectedPage)) StageFail(5);
    if ((presentationPlan || presentationInspect) && entered) StageFail(5);
#endif
    auto policies = IndependentSignaturePolicies(data, password);
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    Lifetimes lifetimes; NativeContext native(process, lifetimes);
    std::atomic<unsigned> state{0}; MemoryWriter writer(state);
    NSDictionary* facts;
    NSDictionary* observedObjects = nil;
    NSData* authoredOutput = nil;
    NSArray<NSData*>* pageOutput = nil;
    NSString* observedReviewText = nil;
    NSDictionary* authoredText = nil;
    NSData* nativeInput = data;
#if DEBUG
    std::unique_ptr<LDUPdfContentResourceConservation> conservation;
    if (editProbeMode) {
        if (!rewrite || selectedAppearance || selectedPage || indices.count != 1 ||
            indices[0].intValue != 0 || policies.populated.count != 0) StageFail(5);
        NSInteger preparationCode = 0;
        conservation = LDUPdfContentResourceConservation::prepareSource(data, editProbeMode, preparationCode);
        if (!conservation) StageFail(preparationCode ? preparationCode : 4);
        nativeInput = conservation->workingInput(preparationCode);
        if (!nativeInput) StageFail(preparationCode ? preparationCode : 4);
        // conservation retains the immutable working bytes through Document's
        // close and every MemorySource callback. Original data/policies/facts
        // expectations remain bound to the selected descriptor, never this copy.
    }
#endif
    {
        Library library(native);
        MemorySource source{static_cast<const uint8_t*>(nativeInput.bytes), nativeInput.length, state};
        FPDF_FILEACCESS access{static_cast<unsigned long>(nativeInput.length), &MemorySource::Read, &source};
        Document document(native, native.Call([&] { return FPDF_LoadCustomDocument(&access, password ? password.UTF8String : nullptr); }));
        if (!document) {
            unsigned long reason = native.Call([] { return FPDF_GetLastError(); });
            if (reason == FPDF_ERR_PASSWORD) StageFail(password ? 7 : 6);
            StageFail(reason == FPDF_ERR_SECURITY ? 5 : 1);
        }
        facts = StageFacts(native, document.get(), policies);
        if (pageInputs) {
            if (!pageCheckpoint()) StageFail(3);
            if ([facts[@"securityRevision"] intValue] != -1 || policies.populated.count != 0) StageFail(9);
            NSInteger code = 0;
            pageOutput = native.Call([&] {
                return pageConservation
                    ? LDUPdfTransformPagesConserving(document.get(), pageInputs, pagePlans, pageCheckpoint, code)
                    : LDUPdfTransformPages(document.get(), pageInputs, pagePlans, pageCheckpoint, code);
            });
            if (!pageOutput || code) StageFail(code ? code : 4);
            if (!pageCheckpoint()) StageFail(3);
        }
        if (textInvocation) {
            NSNumber* page = textInvocation[@"page"];
            NSString* binding = textInvocation[@"binding"];
            if (![facts isEqualToDictionary:expected] || ![page isKindOfClass:NSNumber.class] ||
                page.doubleValue != page.integerValue || page.integerValue < 0 || page.integerValue >= [facts[@"pageCount"] integerValue] ||
                ![binding isKindOfClass:NSString.class] || binding.length != 64 ||
                (rewrite ? (textInvocation[@"command"] == nil || indices.count != 1 || ![indices[0] isEqualToNumber:page])
                         : textInvocation[@"command"] != nil)) StageFail(5);
            if (!textCheckpoint()) StageFail(3);
            if (!rewrite) {
#if DEBUG
                if (entered) entered(); // Actual live document/facts, before borrowed inspection.
#endif
                NSInteger code = 0;
                observedObjects = native.Call([&] {
                    return LDUPdfT033Inspect(document.get(), page.intValue, binding, textInvocation[@"hit"], textCheckpoint, code);
                });
                if (!observedObjects || code != 0) StageFail(code ? code : 4);
                if (!textCheckpoint()) StageFail(3);
            }
        }
        if (presentationInspect) {
            if ([facts[@"securityRevision"] intValue] != -1) StageFail(5);
            NSInteger code = 0;
            observedObjects = native.Call([&] { return LDUPdfPresentationObjects(document.get(), &code); });
            if (!observedObjects || code != 0) StageFail(code ? code : 4);
        }
        if (selectedAuthoring) {
            if (![facts isEqualToDictionary:expected] || [facts[@"securityRevision"] intValue] != -1 || policies.populated.count != 0) StageFail(8);
            const uint32_t selectedFlags = [facts[@"authoredPermissions"] unsignedIntValue];
            const bool reviewOnly = [selectedAuthoring[@"kind"] isEqual:@"sdkReview"] || [selectedAuthoring[@"kind"] isEqual:@"reviewAttachment"] || [selectedAuthoring[@"kind"] isEqual:@"reviewAppearance"] || [selectedAuthoring[@"kind"] isEqual:@"reviewAppearanceIndex"] || [selectedAuthoring[@"kind"] isEqual:@"sdkInkErase"] || [selectedAuthoring[@"kind"] isEqual:@"reviewAppearanceText"];
            if (!reviewOnly && (selectedFlags & (1u << 3)) == 0) StageFail(8);
            if (![selectedAuthoring[@"kind"] isEqual:@"info"] && (selectedFlags & (1u << 5)) == 0) StageFail(8);
            if (!textCheckpoint()) StageFail(3);
            NSInteger code = 0;
            authoredOutput = native.Call([&] { return LDUPdfAuthorSelectedContent(data, selectedAuthoring, textCheckpoint, code); });
            if (!authoredOutput || code) StageFail(code ? code : 4);
            if (!textCheckpoint()) StageFail(3);
            if ([selectedAuthoring[@"kind"] isEqual:@"reviewAppearanceText"]) {
                // Borrow the existing process/library owner. This temporary
                // read-only document contains only the actual selected AP.
#if DEBUG
                // Observation only, in the XCTest host and the pinned owned
                // canary's selected consumer. No wire, parser or owner change.
                NSData *fixedCanaryID=[@"C345A0CA-F077-4E1D-A2CE-1329AF6FAA50" dataUsingEncoding:NSASCIIStringEncoding];
                const bool fixedTextDiagnostic=NSClassFromString(@"XCTestCase")!=Nil &&
                    [data rangeOfData:fixedCanaryID options:0 range:NSMakeRange(0,data.length)].location!=NSNotFound;
                if(fixedTextDiagnostic)NSLog(@"T042-fixed-native carrier-enter");
#endif
                MemorySource bytes{static_cast<const uint8_t*>(authoredOutput.bytes),authoredOutput.length,state};
                FPDF_FILEACCESS input{static_cast<unsigned long>(authoredOutput.length),&MemorySource::Read,&bytes};
                Document appearance(native,native.Call([&]{return FPDF_LoadCustomDocument(&input,nullptr);}));
                if(!appearance || native.Call([&]{return FPDF_GetPageCount(appearance.get());})!=1){
#if DEBUG
                    NSLog(@"T041-review-text-carrier-failed");
                    if(fixedTextDiagnostic)NSLog(@"T042-fixed-native carrier-failure");
#endif
                    StageFail(9);}
                Page page(native,native.Call([&]{return FPDF_LoadPage(appearance.get(),0);}));if(!page){
#if DEBUG
                    NSLog(@"T041-review-text-page-failed");
                    if(fixedTextDiagnostic)NSLog(@"T042-fixed-native page-failure");
#endif
                    StageFail(9);}
                TextPage text(native,native.Call([&]{return FPDFText_LoadPage(page.get());}));if(!text){
#if DEBUG
                    NSLog(@"T041-review-text-textpage-failed");
                    if(fixedTextDiagnostic)NSLog(@"T042-fixed-native text-page-failure");
#endif
                    StageFail(9);}
                int count=native.Call([&]{return FPDFText_CountChars(text.get());});
#if DEBUG
                if(fixedTextDiagnostic)NSLog(@"T042-fixed-native carrier-success charCount=%d",std::max(-1,std::min(4097,count)));
#endif
                if(count<1 || count>4096){
#if DEBUG
                    NSLog(@"T041-review-text-count-failed count=%d",count);
#endif
                    StageFail(count>4096?2:9);}
                double width=native.Call([&]{return FPDF_GetPageWidth(page.get());}),height=native.Call([&]{return FPDF_GetPageHeight(page.get());});
                if(!std::isfinite(width) || !std::isfinite(height) || width<=0 || height<=0){
#if DEBUG
                    NSLog(@"T041-review-text-dimensions-failed");
                    if(fixedTextDiagnostic)NSLog(@"T042-fixed-native carrier-dimensions-failure");
#endif
                    StageFail(9);}
                NSMutableString *result=[NSMutableString string];
                for(int i=0;i<count;++i){if(!textCheckpoint())StageFail(3);
                    unsigned int u=native.Call([&]{return FPDFText_GetUnicode(text.get(),i);});
                    if(u==10 || u==13)continue;
                    if(u==0 || u>0x10ffff || (u>=0xd800 && u<=0xdfff)){
#if DEBUG
                        NSLog(@"T041-review-text-scalar-failed index=%d",i);
                        if(fixedTextDiagnostic)NSLog(@"T042-fixed-native invalid-scalar index=%d",i);
#endif
                        StageFail(9);}
#if DEBUG
                    // Emit scalars only for the fixed canary alphabet. An
                    // unrelated extraction never becomes a document text dump.
                    const bool knownScalar=u==65 || u==100 || u==97 || u==32 || u==101 || u==769 || u==233;
                    if(fixedTextDiagnostic && i<16){
                        if(knownScalar)NSLog(@"T042-fixed-native scalar index=%d codepoint=%u",i,u);
                        else NSLog(@"T042-fixed-native scalar-outside-fixed-alphabet index=%d",i);
                    }
#endif
                    if(u!=32 && u!=9){double l=0,r=0,b=0,t=0;
                        const bool boxReturned=native.Call([&]{return FPDFText_GetCharBox(text.get(),i,&l,&r,&b,&t);});
#if DEBUG
                        if(fixedTextDiagnostic && i<16){
                            auto bounded=[](double n){return std::isfinite(n) && std::abs(n)<=1000000?n:0;};
                            NSLog(@"T042-fixed-native nonspace-box index=%d returned=%d finite=%d l=%.17g r=%.17g b=%.17g t=%.17g",i,boxReturned?1:0,
                                std::isfinite(l)&&std::isfinite(r)&&std::isfinite(b)&&std::isfinite(t)?1:0,bounded(l),bounded(r),bounded(b),bounded(t));
                        }
#endif
                        if(!boxReturned || !std::isfinite(l) || !std::isfinite(r) || !std::isfinite(b) || !std::isfinite(t) || r<=l || t<=b || l<-.5 || b<-.5 || r>width+.5 || t>height+.5){
#if DEBUG
                            NSLog(@"T041-review-text-charbox-failed index=%d returned=%d finite=%d positive=%d left=%d bottom=%d right=%d top=%d",i,boxReturned?1:0,
                                std::isfinite(l)&&std::isfinite(r)&&std::isfinite(b)&&std::isfinite(t)?1:0,r>l&&t>b?1:0,
                                l<-.5,b<-.5,r>width+.5,t>height+.5);
                            if(fixedTextDiagnostic)NSLog(@"T042-fixed-native nonspace-box-failure index=%d",i);
#endif
                            StageFail(9);}}
                    unichar units[2];NSUInteger n=1;if(u<=0xffff)units[0]=unichar(u);else{u-=0x10000;units[0]=unichar(0xd800+(u>>10));units[1]=unichar(0xdc00+(u&1023));n=2;}
                    [result appendString:[[NSString alloc] initWithCharacters:units length:n]];
                }
                observedReviewText=[result copy];
#if DEBUG
                if(fixedTextDiagnostic){
                    NSLog(@"T042-fixed-native returnedUTF16Length=%lu",(unsigned long)result.length);
                    bool fixedUnits=result.length<=16;
                    for(NSUInteger i=0;i<result.length && fixedUnits;++i){unichar u=[result characterAtIndex:i];fixedUnits=u==65 || u==100 || u==97 || u==32 || u==101 || u==769 || u==233;}
                    if(fixedUnits)for(NSUInteger i=0;i<result.length;++i)NSLog(@"T042-fixed-native returnedUTF16 index=%lu unit=%u",(unsigned long)i,(unsigned)[result characterAtIndex:i]);
                    else NSLog(@"T042-fixed-native returnedUTF16-outside-fixed-alphabet");
                    NSLog(@"T042-fixed-native consumer-success");
                }
#endif
                if(!textCheckpoint())StageFail(3);
            }
        }
        if (rewrite) {
            if (![facts isEqualToDictionary:expected] || indices.count == 0 || indices.count > 64) StageFail(4);
            const uint32_t flags = [facts[@"authoredPermissions"] unsignedIntValue];
            // Re-enforce authored edit restrictions on the very native object
            // being mutated, irrespective of owner-unlock effective permissions.
            if ((flags & (1u << 3)) == 0) StageFail(8);
            for (NSNumber* permission in policies.populated) if (permission.unsignedIntValue != 0) StageFail(8);
#if DEBUG
            if (entered) entered(); // Live document/library owners are still held here.
            if ((selectedAppearance != nil) != (selectedPage != nil)) StageFail(4);
            if (selectedAppearance) {
                if (editProbeMode || indices.count != 1 || ![indices[0] isEqualToNumber:selectedPage] ||
                    selectedPage.integerValue < 0 || selectedPage.integerValue >= [facts[@"pageCount"] integerValue] ||
                    policies.populated.count != 0 || [facts[@"securityRevision"] intValue] != -1) StageFail(5);
                const NSInteger code = native.Call([&] {
                    return LDUPdfAppendSelectedAppearance(document.get(), selectedAppearance, selectedPage.intValue);
                });
                if (code != 0) StageFail(code);
            }
            if (editProbeMode) {
                if (indices.count != 1 || indices[0].intValue != 0 || policies.populated.count != 0 || [facts[@"securityRevision"] intValue] != -1) StageFail(5);
                NSInteger bindingCode = 0;
                if (!conservation || !native.Call([&] { return conservation->verifyNative(document.get(), bindingCode); }))
                    StageFail(bindingCode ? bindingCode : 4);
                const NSInteger code = LDUPdfApplyContentEditProbe(document.get(), editProbeMode);
                if (code != 0) StageFail(code);
            }
#endif
            if (textInvocation || presentationPlan) {
                // New helpers generate while their page is live. Validate the
                // selected range even when generic regeneration is skipped.
                std::set<int> selected;
                for (NSNumber* value in indices) {
                    if (![value isKindOfClass:NSNumber.class] || value.doubleValue != value.intValue ||
                        value.intValue < 0 || value.intValue >= [facts[@"pageCount"] intValue] ||
                        !selected.insert(value.intValue).second) StageFail(4);
                }
            }
            if (textInvocation) {
                if (policies.populated.count != 0 || [facts[@"securityRevision"] intValue] != -1) StageFail(8);
                const NSInteger code = native.Call([&] {
                    return LDUPdfT033Apply(document.get(), [textInvocation[@"page"] intValue], textInvocation[@"binding"],
                        textInvocation[@"command"], authoredText, textCheckpoint
#if DEBUG
                        , qualificationRawLoss >= 3 && qualificationRawLoss <= 5 ? qualificationRawLoss : 0
#endif
                    );
                });
                if (code != 0) StageFail(code);
            } else if (imagePacket) {
                if (indices.count != 1 || ![indices[0] isEqual:imagePacket[@"page"]] ||
                    policies.populated.count != 0 || [facts[@"securityRevision"] intValue] != -1) StageFail(5);
                if (imageCheckpoint && !imageCheckpoint()) StageFail(3);
                const NSInteger code = native.Call([&] { return LDUPdfApplyImageEdit(document.get(), imagePacket); });
                if (imageCheckpoint && !imageCheckpoint()) StageFail(3);
                if (code != 0) StageFail(code);
            } else if (presentationPlan) {
                if (policies.populated.count != 0 || [facts[@"securityRevision"] intValue] != -1) StageFail(8);
                if(presentationCheckpoint && !presentationCheckpoint()) StageFail(3);
                const NSInteger code = native.Call([&] { return LDUPdfApplyPresentation(document.get(), presentationPlan, presentationCheckpoint); });
                if(presentationCheckpoint && !presentationCheckpoint()) StageFail(3);
                if (code != 0) StageFail(code);
            }
            std::set<int> seen;
            if (!textInvocation && !presentationPlan) for (NSNumber* value in indices) {
                int index = value.intValue;
                if (index < 0 || index >= [facts[@"pageCount"] intValue] || !seen.insert(index).second) StageFail(4);
                Page page(native, native.Call([&] { return FPDF_LoadPage(document.get(), index); }));
                if (!page || !native.Call([&] { return FPDFPage_GenerateContent(page.get()); })) StageFail(4);
            }
            if (textCheckpoint && !textCheckpoint()) StageFail(3);
            if (presentationCheckpoint && !presentationCheckpoint()) StageFail(3);
            const FPDF_BOOL saved = native.Call([&] { return FPDF_SaveAsCopy(document.get(), &writer, FPDF_NO_INCREMENTAL); });
            if (textCheckpoint && !textCheckpoint()) StageFail(3);
            if (presentationCheckpoint && !presentationCheckpoint()) StageFail(3);
            // No REMOVE_SECURITY, incremental flag, imported-page rebuild or canary.
            if (!saved || writer.failed || writer.bytes.empty()) StageFail(writer.failed && writer.failure == ErrorCode::resourceLimit ? 2 : 4);
        }
    }
    if (lifetimes.acquired != lifetimes.relinquished || lifetimes.initialized != 1 || lifetimes.destroyed != 1 || process.activeNativeCalls != 0) StageFail(4);
    if (pageInputs) return pageOutput;
    if (selectedAuthoring) return observedReviewText ? (id)observedReviewText : (id)authoredOutput;
    if (!rewrite) return (textInvocation || presentationInspect) ? observedObjects : facts;
    NSData *output = [NSData dataWithBytes:writer.bytes.data() length:writer.bytes.size()];
    if(presentationPlan && presentationCheckpoint) {
        NSInteger code=0;
        NSData *conserved=LDUPdfConservePresentation(data,output,presentationPlan,presentationCheckpoint,code
#if DEBUG
            ,presentationRawLoss
#endif
        );
        if(!conserved) StageFail(code ? code : 4);return conserved;
    }
    if (textInvocation || imagePacket) {
        // The real producer and borrowed handles have finished. This helper
        // owns only bounded memory graphs, under this SAME Process reservation.
        // It must prove the raw candidate before preserving original streams.
        NSInteger code = 0;
        BOOL (^checkpoint)(void) = textCheckpoint ?: imageCheckpoint;
        // Legacy bridge prefixes remain callable; current services always pass
        // their actual job checkpoint. No second ownership/lifecycle is entered.
        if (!checkpoint) checkpoint = ^BOOL { return YES; };
        NSData *conserved = LDUPdfConserveEditing(data, output,
            textInvocation ? [textInvocation[@"page"] integerValue] : [imagePacket[@"page"] integerValue],
            textInvocation != nil, authoredText, checkpoint, code
#if DEBUG
            , qualificationRawLoss <= 2 || qualificationRawLoss >= 6 ? qualificationRawLoss : 0
#endif
        );
        if (!conserved) StageFail(code ? code : 4);
        return conserved;
    }
#if DEBUG
    if (conservation) {
        NSInteger code = 0;
        NSData *conserved = conservation->finish(output, code);
        if (!conserved) StageFail(code ? code : 4);
        return conserved;
    }
#endif
    return output;
}

// Validate every structural edge before making any outline-link marker. This
// parser is independent of qpdf/PDFKit and only indexes Catalog.Outlines nodes.
// Custom keys with the same names elsewhere retain their entire object values.
struct ReaderOutlineGraph {
    CGPDFDictionaryRef root = nullptr;
    std::vector<CGPDFDictionaryRef> nodes;
    std::set<CGPDFDictionaryRef> seen;
    std::map<CGPDFDictionaryRef, NSInteger> ids;
    static CGPDFDictionaryRef child(CGPDFDictionaryRef value, const char *key) {
        if (!SignatureKeyPresent(value, key)) return nullptr;
        CGPDFDictionaryRef result = nullptr;
        if (!CGPDFDictionaryGetDictionary(value, key, &result) || !result) StageFail(5);
        return result;
    }
    static bool count(CGPDFDictionaryRef value, CGPDFInteger& result) {
        if (!SignatureKeyPresent(value, "Count")) return false;
        if (!CGPDFDictionaryGetInteger(value, "Count", &result) || result < -1024 || result > 1024) StageFail(5);
        return true;
    }
    // Returns visible descendants, proving all signed Count values recursively.
    int visit(CGPDFDictionaryRef parent, unsigned depth) {
        auto item = child(parent, "First"); CGPDFDictionaryRef previous = nullptr;
        int visible = 0;
        while (item) {
            if (depth > 32 || nodes.size() >= 1024) StageFail(2);
            if (!seen.insert(item).second || child(item, "Parent") != parent || child(item, "Prev") != previous) StageFail(5);
            ids[item] = static_cast<NSInteger>(nodes.size()); nodes.push_back(item);
            int descendants = visit(item, depth + 1); CGPDFInteger n = 0; bool present = count(item, n);
            if (descendants == 0 ? (present && n != 0) : (!present || n == 0 || std::abs(n) != descendants)) StageFail(5);
            visible += 1 + (n > 0 ? descendants : 0);
            previous = item; item = child(item, "Next");
        }
        if (child(parent, "Last") != previous) StageFail(5);
        return visible;
    }
    explicit ReaderOutlineGraph(CGPDFDictionaryRef catalog) {
        root = child(catalog, "Outlines"); if (!root) return;
        if (SignatureKeyPresent(root, "Parent") || SignatureKeyPresent(root, "Prev") || SignatureKeyPresent(root, "Next")) StageFail(5);
        seen.insert(root); ids[root] = -1;
        int visible = visit(root, 0); CGPDFInteger n = 0; bool present = count(root, n);
        if (visible == 0 ? (present && n != 0) : (!present || n != visible)) StageFail(5);
    }
    id canonical(CGInventory& inventory) {
        NSMutableArray *entries = [NSMutableArray array];
        for (auto node : nodes) [entries addObject:inventory.dictionary(node, 0)];
        return @[@"reader-outlines", inventory.dictionary(root, 0), entries];
    }
};

NSData* DocumentInventory(CGPDFDocumentRef document, CGInventory::Mode mode) {
    size_t count = CGPDFDocumentGetNumberOfPages(document);
    if (count == 0 || count > 1000) StageFail(2);
    CGInventory inventory(mode);
    for (size_t index = 1; index <= count; ++index) {
        CGPDFPageRef page = CGPDFDocumentGetPage(document, index);
        if (!page || !CGPDFPageGetDictionary(page)) StageFail(4);
        inventory.pages.emplace(CGPDFPageGetDictionary(page), index);
    }
    NSMutableArray* root = [NSMutableArray array];
    CGPDFDictionaryRef catalog = CGPDFDocumentGetCatalog(document);
    if (!catalog) StageFail(4);
    // Reader mode refuses encryption; it never silently expands that profile.
    const bool reader = mode == CGInventory::Mode::reader;
    if (reader && CGPDFDocumentIsEncrypted(document)) StageFail(5);
    std::unique_ptr<ReaderOutlineGraph> outlines;
    if (reader) {
        outlines = std::make_unique<ReaderOutlineGraph>(catalog);
        inventory.outlineIDs = outlines->ids;
    }
    // Every catalog entry except the structurally rewritten page tree is compared.
    struct CatalogKeys { std::vector<std::string> keys; bool failed = false; } keys;
    CGPDFDictionaryApplyFunction(catalog, [](const char* key, CGPDFObjectRef, void* context) {
        auto& keys = *static_cast<CatalogKeys*>(context);
        try { if (!key || keys.keys.size() > 10000) keys.failed = true; else keys.keys.emplace_back(key); }
        catch (...) { keys.failed = true; }
    }, &keys);
    if (keys.failed) StageFail(2);
    std::sort(keys.keys.begin(), keys.keys.end());
    for (auto& key : keys.keys) {
        if (key == "Pages") continue;
        if (inventory.isApply() && key == "Parent") StageFail(LDUPdfApplyInventoryErrorUnverifiedRelationship);
        CGPDFObjectRef object;
        if (!CGPDFDictionaryGetObject(catalog, key.c_str(), &object)) StageFail(4);
        id value = reader && key == "Outlines" ? outlines->canonical(inventory) : inventory.object(object);
        [root addObject:@[[NSString stringWithUTF8String:key.c_str()], value]];
    }
    CGPDFDictionaryRef info = CGPDFDocumentGetInfo(document);
    [root addObject:@[@"Info", info ? inventory.dictionary(info, 0) : @[@"absent"]]];
    for (size_t index = 1; index <= count; ++index) {
        CGPDFDictionaryRef page = CGPDFPageGetDictionary(CGPDFDocumentGetPage(document, index));
        if (inventory.isApply()) {
            // Apply compares decoded page content separately. Admit only
            // dictionary-free stream parameters on that path too.
            CGPDFStreamRef contents = nullptr;
            if (CGPDFDictionaryGetStream(page, "Contents", &contents) && contents)
                inventory.dictionary(CGPDFStreamGetDictionary(contents), 0, CGInventory::DictionaryKind::pageContent);
        }
        // Full annotation dictionaries include link actions/destinations, widget
        // definitions, values/appearance streams, not just annotation counts.
        CGPDFObjectRef annotations;
        [root addObject:@[@"Annots", @(index), CGPDFDictionaryGetObject(page, "Annots", &annotations) ? inventory.object(annotations) : @[@"absent"]]];
        // Resources include images, fonts and nested form XObjects. Resolve
        // inheritance explicitly; compare their independently decoded structures.
        CGPDFDictionaryRef ancestor = page;
        CGPDFObjectRef resources = nullptr;
        std::set<CGPDFDictionaryRef> ancestry;
        for (unsigned depth = 0; ancestor && depth <= 32; ++depth) {
            if (!ancestry.insert(ancestor).second) StageFail(5);
            if (CGPDFDictionaryGetObject(ancestor, "Resources", &resources)) break;
            CGPDFDictionaryRef parent = nullptr;
            if (!CGPDFDictionaryGetDictionary(ancestor, "Parent", &parent)) break;
            ancestor = parent;
            if (depth == 32) StageFail(5);
        }
        [root addObject:@[@"Resources", @(index), resources ? inventory.object(resources) : @[@"absent"]]];
    }
    NSError* error;
    NSData* result = [NSJSONSerialization dataWithJSONObject:root options:NSJSONWritingSortedKeys error:&error];
    if (!result || result.length > kOutputLimit) StageFail(2);
    return result;
}

NSData* IndependentInventory(NSData* bytes, NSString* password, bool reader = false) {
    if (bytes.length == 0 || bytes.length > kOutputLimit) StageFail(2);
    CGDocumentOwner document(bytes, password);
    return DocumentInventory(document.get(), reader ? CGInventory::Mode::reader : CGInventory::Mode::legacy);
}

#if DEBUG
// Paired independent-inventory regressions for DelimitUndeclaredLengthFontProgram,
// run on real CoreGraphics-parsed PDFs. Positives reproduce the observed PDFKit
// input (no /Length, one EOL marker) versus the PDFium full save (declared
// /Length); every loss must stay unequal.
NSData* DelimiterFixturePDF(const std::string& streamDictionary, const std::string& payload) {
    std::vector<std::string> objects = {
        "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Font << /F1 4 0 R >> >> >>",
        "<< /Type /Font /Subtype /TrueType /BaseFont /Fixture /FontDescriptor 5 0 R >>",
        "<< /Type /FontDescriptor /FontName /Fixture /Flags 32 /FontFile2 6 0 R >>",
        streamDictionary + "\nstream\n" + payload + "endstream"};
    std::string pdf = "%PDF-1.7\n"; std::vector<size_t> offsets;
    for (size_t i = 0; i < objects.size(); ++i) {
        offsets.push_back(pdf.size());
        pdf += std::to_string(i + 1) + " 0 obj\n" + objects[i] + "\nendobj\n";
    }
    const size_t xref = pdf.size();
    pdf += "xref\n0 " + std::to_string(objects.size() + 1) + "\n0000000000 65535 f \n";
    for (size_t offset : offsets) { char line[32]; snprintf(line, sizeof line, "%010zu 00000 n \n", offset); pdf += line; }
    pdf += "trailer\n<< /Size " + std::to_string(objects.size() + 1) + " /Root 1 0 R >>\nstartxref\n" + std::to_string(xref) + "\n%%EOF\n";
    return [NSData dataWithBytes:pdf.data() length:pdf.size()];
}

bool UndeclaredLengthDelimiterSyntheticCheck() {
    // Embedded LF/CR/NUL bytes stay program data; the last byte is not an EOL.
    const std::string program = std::string("true", 4) + std::string("\0\1\0\0", 4) + "fixture-font-program" +
        std::string("\x7f\n\0\x01", 4);
    const std::string n = std::to_string(program.size()), changed = program.substr(0, program.size() - 1) + "\x0e";
    auto undeclared = [&](const std::string& extra, const std::string& keys = "") {
        return DelimiterFixturePDF("<< /Length1 " + n + keys + " >>", program + extra);
    };
    auto declared = [&](const std::string& bytes, const std::string& length1) {
        return DelimiterFixturePDF("<< /Length " + std::to_string(bytes.size()) + length1 + " >>", bytes + "\n");
    };
    NSData* saved = declared(program, " /Length1 " + n);
    struct Pair { NSData* before; NSData* after; bool equal; };
    const std::vector<Pair> pairs = {
        {undeclared("\n"), saved, true}, {undeclared("\r\n"), saved, true}, {undeclared("\r"), saved, true},
        {undeclared("\n"), declared(changed, " /Length1 " + n), false},           // changed program byte
        {undeclared("\n"), declared(program + "\n", " /Length1 " + n), false},    // declared data keeps the byte
        {declared(program + "\n", " /Length1 " + n), saved, false},      // declared trailing data byte lost
        {undeclared(std::string(1, '\0')), saved, false},                // non-EOL trailing byte
        {undeclared("\n\n"), saved, false},                              // two markers
        {undeclared(" \n"), saved, false},                               // whitespace before marker
        {DelimiterFixturePDF("<< >>", program + "\n"), declared(program, ""), false},             // no /Length1
        // /Length1 one short of the data: N+1 recovered bytes must not collapse
        // onto the N-byte save, which they would if only "strip a final EOL" held.
        {DelimiterFixturePDF("<< /Length1 " + std::to_string(program.size() - 1) + " >>", program + "\n"),
            declared(program, " /Length1 " + std::to_string(program.size() - 1)), false},
        {DelimiterFixturePDF("<< /Length1 " + n + ".0 >>", program + "\n"), declared(program, " /Length1 " + n + ".0"), false},
        {DelimiterFixturePDF("<< /Length1 0 >>", program + "\n"), declared(program, " /Length1 0"), false},
        {undeclared("\n", " /Length2 0 /Length3 0"), declared(program, " /Length1 " + n + " /Length2 0 /Length3 0"), false},
        {undeclared("\n", " /Subtype /OpenType"), declared(program, " /Length1 " + n + " /Subtype /OpenType"), false}};
    for (size_t i = 0; i < pairs.size(); ++i) {
        NSData* left = IndependentInventory(pairs[i].before, nil);
        NSData* right = IndependentInventory(pairs[i].after, nil);
        if ([left isEqualToData:right] != pairs[i].equal) {
            NSLog(@"LDUPdf delimiter regression category=delimiter-pair-%zu-failed", i);
            return false;
        }
    }
    return true;
}
#endif


#if DEBUG
// Finish the worker's fresh OCR producer, not an arbitrary document rewrite.
// The Swift compositor has retained an admitted image-only base and authored
// only black visible glyphs. It deliberately has NOT authored erasure paths.
// All paths inserted here therefore have exact producer identity and geometry;
// no source path is searched, inferred from color, or recolored.
NSData* FinishEditableOCR(NSData* data, NSArray<NSArray<NSArray<NSNumber*>*>*>* masksByPage, const char** gate) {
    *gate = "input";
    if (data.length == 0 || data.length > kInputLimit || masksByPage.count == 0 || masksByPage.count > 8) StageFail(2);
    auto policies = IndependentSignaturePolicies(data, nil);
    if (policies.populated.count != 0) StageFail(8);
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    Lifetimes lifetimes; NativeContext native(process, lifetimes);
    std::atomic<unsigned> state{0}; MemoryWriter writer(state);
    struct MaskBounds { float left, bottom, right, top; };
    std::vector<std::vector<MaskBounds>> authored(masksByPage.count);
    std::vector<int> prefixes(masksByPage.count, 0), textCounts(masksByPage.count, 0);
    {
        Library library(native);
        MemorySource source{static_cast<const uint8_t*>(data.bytes), data.length, state};
        FPDF_FILEACCESS access{static_cast<unsigned long>(data.length), &MemorySource::Read, &source};
        Document document(native, native.Call([&] { return FPDF_LoadCustomDocument(&access, nullptr); }));
        if (!document) StageFail(1);
        NSDictionary* facts = StageFacts(native, document.get(), policies);
        if ([facts[@"securityRevision"] intValue] != -1 || ([facts[@"authoredPermissions"] unsignedIntValue] & (1u << 3)) == 0) StageFail(8);
        if (native.Call([&] { return FPDF_GetPageCount(document.get()); }) != static_cast<int>(masksByPage.count)) StageFail(5);
        for (NSUInteger pageIndex = 0; pageIndex < masksByPage.count; ++pageIndex) {
            NSArray* masks = masksByPage[pageIndex];
            if (![masks isKindOfClass:[NSArray class]] || masks.count > 256) StageFail(2);
            if (masks.count == 0) continue; // unselected/existing-text page: no regeneration
            Page page(native, native.Call([&] { return FPDF_LoadPage(document.get(), static_cast<int>(pageIndex)); }));
            if (!page) StageFail(1);
            *gate = "cropBox";
            float cropLeft = 0, cropBottom = 0, cropRight = 0, cropTop = 0;
            if (!native.Call([&] { return FPDFPage_GetCropBox(page.get(), &cropLeft, &cropBottom, &cropRight, &cropTop); })) StageFail(4);
            *gate = "pageObjects";
            const int count = native.Call([&] { return FPDFPage_CountObjects(page.get()); });
            if (count <= 0 || count > 4096) StageFail(2);
            int firstText = count;
            for (int index = 0; index < count; ++index) {
                auto object = native.Call([&] { return FPDFPage_GetObject(page.get(), index); });
                if (!object) StageFail(4);
                const int type = native.Call([&] { return FPDFPageObj_GetType(object); });
                if (type == FPDF_PAGEOBJ_TEXT) {
                    if (firstText == count) firstText = index;
                    if (native.Call([&] { return FPDFTextObj_GetTextRenderMode(object); }) != FPDF_TEXTRENDERMODE_FILL) StageFail(5);
                    FS_MATRIX matrix{};
                    if (!native.Call([&] { return FPDFPageObj_GetMatrix(object, &matrix); }) ||
                        !std::isfinite(matrix.a) || !std::isfinite(matrix.b) || !std::isfinite(matrix.c) ||
                        !std::isfinite(matrix.d) || !std::isfinite(matrix.e) || !std::isfinite(matrix.f) ||
                        !native.Call([&] { return FPDFPageObj_SetMatrix(object, &matrix); }) ||
                        !native.Call([&] { return FPDFPageObj_SetFillColor(object, 0, 0, 0, 255); })) StageFail(4);
                    // Canonicalize newly authored glyph matrices at producer
                    // time, BEFORE the strict generated comparator's baseline.
                } else if (type != FPDF_PAGEOBJ_IMAGE || firstText != count) {
                    // Regenerating an unqualified source vector/Form could
                    // change its graphics state. Refuse; never repaint it.
                    StageFail(5);
                }
            }
            if (firstText == 0 || firstText == count) StageFail(5);
            prefixes[pageIndex] = firstText; textCounts[pageIndex] = count - firstText;
            *gate = "maskInsertion";
            for (NSUInteger index = 0; index < masks.count; ++index) {
                NSArray* values = masks[index];
                if (![values isKindOfClass:[NSArray class]] || values.count != 4) StageFail(5);
                float coordinates[4];
                for (NSUInteger component = 0; component < 4; ++component) {
                    if (![values[component] isKindOfClass:[NSNumber class]]) StageFail(5);
                    coordinates[component] = [values[component] floatValue];
                    if (!std::isfinite(coordinates[component])) StageFail(5);
                }
                const float left = coordinates[0], bottom = coordinates[1], right = coordinates[2], top = coordinates[3];
                if (!(left >= cropLeft && bottom >= cropBottom && right <= cropRight && top <= cropTop && right > left && top > bottom)) StageFail(5);
                Object path(native, native.Call([&] { return FPDFPageObj_CreateNewRect(left, bottom, right - left, top - bottom); }));
                if (!path || !native.Call([&] { return FPDFPageObj_SetFillColor(path.get(), 255, 255, 255, 255); }) ||
                    !native.Call([&] { return FPDFPath_SetDrawMode(path.get(), FPDF_FILLMODE_WINDING, false); })) StageFail(4);
                native.Call([&] { FPDFPageObj_SetBlendMode(path.get(), "Normal"); });
                // Refresh the newly constructed path's cached bounds through
                // the public API before recording them. Identity changes no
                // geometry; serialization must still match exactly afterward.
                const FS_MATRIX identity{1, 0, 0, 1, 0, 0};
                if (!native.Call([&] { return FPDFPageObj_SetMatrix(path.get(), &identity); })) StageFail(4);
                MaskBounds bounds{};
                if (!native.Call([&] { return FPDFPageObj_GetBounds(path.get(), &bounds.left, &bounds.bottom, &bounds.right, &bounds.top); })) StageFail(4);
                authored[pageIndex].push_back(bounds);
                // Pinned InsertObjectAtIndex transfers ownership to PDFium.
                // Release our RAII owner before transfer, including refusal.
                auto consumed = path.release();
                if (!native.Call([&] { return FPDFPage_InsertObjectAtIndex(page.get(), consumed, static_cast<size_t>(firstText) + index); })) StageFail(4);
            }
            if (!native.Call([&] { return FPDFPage_GenerateContent(page.get()); })) StageFail(4);
        }
        if (!native.Call([&] { return FPDF_SaveAsCopy(document.get(), &writer, FPDF_NO_INCREMENTAL); }) ||
            writer.failed || writer.bytes.empty()) StageFail(4);
        // Check the ACTUAL serialized producer bytes: ordered image base,
        // exactly our native white paths, then visible glyphs. Independent
        // rendering/preservation still belongs to the unchanged verifier/tests.
        Document saved(native, native.Call([&] { return FPDF_LoadMemDocument64(writer.bytes.data(), writer.bytes.size(), nullptr); }));
        if (!saved || native.Call([&] { return FPDF_GetPageCount(saved.get()); }) != static_cast<int>(masksByPage.count)) StageFail(4);
        for (NSUInteger pageIndex = 0; pageIndex < masksByPage.count; ++pageIndex) {
            if (authored[pageIndex].empty()) continue;
            Page page(native, native.Call([&] { return FPDF_LoadPage(saved.get(), static_cast<int>(pageIndex)); }));
            if (!page) StageFail(4);
            *gate = "savedObjectCount";
            const int expectedCount = prefixes[pageIndex] + static_cast<int>(authored[pageIndex].size()) + textCounts[pageIndex];
            if (native.Call([&] { return FPDFPage_CountObjects(page.get()); }) != expectedCount) StageFail(4);
            for (int index = 0; index < expectedCount; ++index) {
                auto object = native.Call([&] { return FPDFPage_GetObject(page.get(), index); });
                if (!object) StageFail(4);
                const int maskIndex = index - prefixes[pageIndex];
                const int type = native.Call([&] { return FPDFPageObj_GetType(object); });
                if (maskIndex < 0) { if (type != FPDF_PAGEOBJ_IMAGE) StageFail(4); }
                else if (maskIndex < static_cast<int>(authored[pageIndex].size())) {
                    *gate = "savedMaskColor";
                    unsigned r = 0, g = 0, b = 0, a = 0; int fill = 0; FPDF_BOOL stroke = true;
                    MaskBounds bounds{}; const auto& expected = authored[pageIndex][maskIndex];
                    if (type != FPDF_PAGEOBJ_PATH ||
                        !native.Call([&] { return FPDFPageObj_GetFillColor(object, &r, &g, &b, &a); }) ||
                        r != 255 || g != 255 || b != 255 || a != 255 ||
                        !native.Call([&] { return FPDFPath_GetDrawMode(object, &fill, &stroke); }) || fill != FPDF_FILLMODE_WINDING || stroke) StageFail(4);
                    *gate = "savedMaskBounds";
                    if (!native.Call([&] { return FPDFPageObj_GetBounds(object, &bounds.left, &bounds.bottom, &bounds.right, &bounds.top); }) ||
                        bounds.left != expected.left || bounds.bottom != expected.bottom || bounds.right != expected.right || bounds.top != expected.top) StageFail(4);
                } else if (type != FPDF_PAGEOBJ_TEXT || native.Call([&] { return FPDFTextObj_GetTextRenderMode(object); }) != FPDF_TEXTRENDERMODE_FILL) StageFail(4);
            }
        }
    }
    if (lifetimes.acquired != lifetimes.relinquished || lifetimes.initialized != 1 || lifetimes.destroyed != 1 || process.activeNativeCalls != 0) StageFail(4);
    return [NSData dataWithBytes:writer.bytes.data() length:writer.bytes.size()];
}

// Uses the existing public-C bridge lifetime gate. Never initialize a second
// PDFium lifecycle in another translation unit or leave a live text page across
// object mutation. This is a deliberately bounded synthetic feasibility edit.
NSData* EditOCRText(NSData* data, NSString* oldText, NSString* replacement) {
    if (data.length == 0 || data.length > kInputLimit || oldText.length == 0 || oldText.length > 256 ||
        replacement.length == 0 || replacement.length > 256) StageFail(2);
    auto policies = IndependentSignaturePolicies(data, nil);
    if (policies.populated.count != 0) StageFail(8);
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    Lifetimes lifetimes; NativeContext native(process, lifetimes);
    std::atomic<unsigned> state{0}; MemoryWriter writer(state);
    {
        Library library(native);
        MemorySource source{static_cast<const uint8_t*>(data.bytes), data.length, state};
        FPDF_FILEACCESS access{static_cast<unsigned long>(data.length), &MemorySource::Read, &source};
        Document document(native, native.Call([&] { return FPDF_LoadCustomDocument(&access, nullptr); }));
        if (!document) StageFail(1);
        NSDictionary* facts = StageFacts(native, document.get(), policies);
        if ([facts[@"securityRevision"] intValue] != -1 || ([facts[@"authoredPermissions"] unsignedIntValue] & (1u << 3)) == 0) StageFail(8);
        Page page(native, native.Call([&] { return FPDF_LoadPage(document.get(), 0); }));
        if (!page) StageFail(1);
        FPDF_PAGEOBJECT selected = nullptr;
        {
            TextPage text(native, native.Call([&] { return FPDFText_LoadPage(page.get()); }));
            if (!text) StageFail(4);
            const int count = native.Call([&] { return FPDFPage_CountObjects(page.get()); });
            if (count < 0 || count > 4096) StageFail(2);
            for (int index = 0; index < count; ++index) {
                auto object = native.Call([&] { return FPDFPage_GetObject(page.get(), index); });
                if (!object || native.Call([&] { return FPDFPageObj_GetType(object); }) != FPDF_PAGEOBJ_TEXT) continue;
                const unsigned long size = native.Call([&] { return FPDFTextObj_GetText(object, text.get(), nullptr, 0); });
                if (size < 2 || size > 2048 || size % 2) StageFail(4);
                std::vector<FPDF_WCHAR> buffer(size / 2);
                if (native.Call([&] { return FPDFTextObj_GetText(object, text.get(), buffer.data(), size); }) != size) StageFail(4);
                NSString* value = [[NSString alloc] initWithBytes:buffer.data() length:size - 2 encoding:NSUTF16LittleEndianStringEncoding];
                if (![value isEqualToString:oldText]) continue;
                const auto mode = native.Call([&] { return FPDFTextObj_GetTextRenderMode(object); });
                if (mode != FPDF_TEXTRENDERMODE_FILL || selected) StageFail(5);
                selected = object; // borrowed from the still-live page
            }
        } // text handle invalidated BEFORE FPDFText_SetText
        if (!selected) StageFail(5);
        NSData* utf16 = [replacement dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
        if (!utf16 || utf16.length == 0) StageFail(5);
        std::vector<FPDF_WCHAR> buffer(utf16.length / 2 + 1, 0);
        std::memcpy(buffer.data(), utf16.bytes, utf16.length);
        if (!native.Call([&] { return FPDFText_SetText(selected, buffer.data()); }) ||
            !native.Call([&] { return FPDFPage_GenerateContent(page.get()); })) StageFail(4);
        if (!native.Call([&] { return FPDF_SaveAsCopy(document.get(), &writer, FPDF_NO_INCREMENTAL); }) ||
            writer.failed || writer.bytes.empty()) StageFail(4);
    }
    if (lifetimes.acquired != lifetimes.relinquished || lifetimes.initialized != 1 || lifetimes.destroyed != 1 || process.activeNativeCalls != 0) StageFail(4);
    return [NSData dataWithBytes:writer.bytes.data() length:writer.bytes.size()];
}
#endif

id StageError(NSError** error, NSInteger code) {
    if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:code userInfo:@{NSLocalizedDescriptionKey:@"The private PDF stage was refused."}];
    return nil;
}
}

@implementation LDUPdfSDKReviewMetadata
- (instancetype)initWithTextBoxText:(NSString *)text bounds:(NSArray<NSNumber *> *)bounds producerAuthor:(NSString *)author
    trustedTables:(NSArray<NSData *> *)tables glyphLayout:(NSArray<NSNumber *> *)layout {
    if((self=[self initWithPracticalText:text fontSize:12 bounds:bounds producerAuthor:author trustedTables:tables glyphLayout:layout]))_kind=LDUPdfSDKReviewMetadataKindTextBox;
    return self;
}
- (instancetype)initWithOrdinaryText:(NSString *)text kind:(NSString *)kind bounds:(NSArray<NSNumber *> *)bounds
    author:(NSString *)author callout:(NSArray<NSNumber *> *)callout trustedTables:(NSArray<NSData *> *)tables glyphPairs:(NSArray<NSNumber *> *)pairs {
    if((self=[self initWithPracticalText:text fontSize:12 bounds:bounds producerAuthor:author trustedTables:tables glyphLayout:pairs])) {
        _kind=LDUPdfSDKReviewMetadataKindOrdinaryText;_ordinaryKind=[kind copy];
        if([callout isKindOfClass:NSArray.class] && callout.count<=6) {
            NSMutableArray *values=[NSMutableArray arrayWithCapacity:callout.count];
            for(id value in callout) {
                if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() || !std::isfinite([value doubleValue]))return self;
                [values addObject:@([value doubleValue])];
            }
            _callout=[values copy];
        }
    }return self;
}
- (instancetype)initWithPracticalText:(NSString *)text fontSize:(double)size bounds:(NSArray<NSNumber *> *)bounds
    producerAuthor:(NSString *)author trustedTables:(NSArray<NSData *> *)tables glyphLayout:(NSArray<NSNumber *> *)layout {
    if((self=[super init])) {
        _kind=LDUPdfSDKReviewMetadataKindPracticalText;_text=[text copy];_fontName=@"Helvetica";
        _fontSize=size;_producerAuthor=[author copy];
        auto numbers=[](NSArray *input,NSUInteger limit)->NSArray<NSNumber *> * {
            if(![input isKindOfClass:NSArray.class] || input.count>limit)return nil;
            NSMutableArray *out=[NSMutableArray arrayWithCapacity:input.count];
            for(id v in input) {if(![v isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)v)==CFBooleanGetTypeID() || !std::isfinite([v doubleValue]))return nil;[out addObject:@([v doubleValue])];}
            return [out copy];
        };
        _textBounds=numbers(bounds,4);_glyphLayout=numbers(layout,32768);
        if([tables isKindOfClass:NSArray.class] && tables.count==13) {
            NSMutableArray *out=[NSMutableArray arrayWithCapacity:13];NSUInteger total=0;
            for(id value in tables) {
                if(![value isKindOfClass:NSData.class] || [value length]>1048576 || total>4194304-[value length])return self;
                total+=[value length];[out addObject:[value copy]];
            }
            _trustedTables=[out copy];
        }
    }return self;
}
- (instancetype)initWithBoxKind:(NSString *)kind points:(NSArray<NSNumber *> *)points
    color:(NSArray<NSNumber *> *)color width:(double)width producerAuthor:(NSString *)producerAuthor {
    if((self=[super init])) {
        _kind=([kind isEqualToString:@"line"] || [kind isEqualToString:@"arrow"])?LDUPdfSDKReviewMetadataKindLineGeometry:LDUPdfSDKReviewMetadataKindBoxGeometry;_shapeKind=[kind copy];
        _shapeWidth=width;_producerAuthor=[producerAuthor copy];
        // Copy scalar values, not caller-owned mutable containers. Invalid
        // arrays stay nil and fail the native closed-record validation.
        auto freeze=[](NSArray *values,NSUInteger maximum)->NSArray<NSNumber *> * {
            if(![values isKindOfClass:NSArray.class] || values.count>maximum)return nil;
            NSMutableArray<NSNumber *> *copy=[NSMutableArray arrayWithCapacity:values.count];
            for(id value in values) {
                if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() ||
                   !std::isfinite([value doubleValue]))return nil;
                [copy addObject:@([value doubleValue])];
            }
            return [copy copy];
        };
        _shapePoints=freeze(points,512);_shapeColor=freeze(color,4);
    }
    return self;
}
- (instancetype)initWithSingleLineText:(NSString *)text fontName:(NSString *)fontName fontSize:(double)fontSize producerAuthor:(NSString *)producerAuthor {
    if((self=[self initWithText:text fontName:fontName fontSize:fontSize]))_producerAuthor=[producerAuthor copy];
    return self;
}
- (instancetype)initWithInkOpacity:(double)opacity {
    if((self=[super init])) {_kind=LDUPdfSDKReviewMetadataKindInkOpacity;_opacity=opacity;}
    return self;
}
- (instancetype)initWithText:(NSString *)text fontName:(NSString *)fontName fontSize:(double)fontSize {
    if((self=[super init])) {_kind=LDUPdfSDKReviewMetadataKindTypedText;_text=[text copy];_fontName=[fontName copy];_fontSize=fontSize;}
    return self;
}
@end

@implementation LDUPdfNativeStage
+ (BOOL)verifyOrdinaryReview:(NSData *)bytes page:(NSInteger)page annotationIndex:(NSInteger)index
    annotationID:(NSString *)identity metadata:(LDUPdfSDKReviewMetadata *)metadata
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError **)error {
    NSInteger code=0;if(LDUPdfVerifyOrdinaryReview(bytes,page,index,identity,metadata,safePoint,code))return YES;
    StageError(error,code?code:4);return NO;
}
+ (BOOL)verifyPracticalReview:(NSData *)bytes page:(NSInteger)page annotationIndex:(NSInteger)index
    annotationID:(NSString *)identity metadata:(LDUPdfSDKReviewMetadata *)metadata
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError **)error {
    NSInteger code=0;if(LDUPdfVerifyPracticalReview(bytes,page,index,identity,metadata,safePoint,code))return YES;
    StageError(error,code?code:4);return NO;
}
+ (BOOL)verifyReviewFont:(NSData *)subset trustedTables:(NSArray<NSData *> *)tables usedGlyphs:(NSArray<NSNumber *> *)pairs
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError **)error {
    NSInteger code=0;if(LDUPdfVerifyReviewFont(subset,tables,pairs,safePoint,code))return YES;
    StageError(error,code?code:4);return NO;
}
+ (NSData*)presentationRewriteCheckedPDF:(NSData*)data expectedFacts:(NSDictionary*)facts plan:(NSDictionary*)plan safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try {
        if(![plan isKindOfClass:NSDictionary.class] || plan.count!=1 || ![plan[@"rows"] isKindOfClass:NSArray.class] || [plan[@"rows"] count]==0 || [plan[@"rows"] count]>64) StageFail(5);
        NSMutableArray *indices=[NSMutableArray array];
        for(id row in plan[@"rows"]) {if(![row isKindOfClass:NSDictionary.class] || ![row[@"page"] isKindOfClass:NSNumber.class]) StageFail(5);[indices addObject:row[@"page"]];}
        return RunStage(data,nil,facts,indices,true
#if DEBUG
            ,nil,nil,nil,nil
#endif
            ,nil,nil,nil,plan,false,nil,nil
#if DEBUG
            ,0
#endif
            ,safePoint);
    } catch(const StageFailure& f) {return StageError(error,f.code);}catch(...) {return StageError(error,4);}
    } @catch(NSException*) {return StageError(error,4);}
}
#if DEBUG
+ (NSData*)presentationRawLossForQualificationPDF:(NSData*)data expectedFacts:(NSDictionary*)facts plan:(NSDictionary*)plan loss:(NSInteger)loss safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try {
        if(![plan isKindOfClass:NSDictionary.class] || plan.count!=1 || ![plan[@"rows"] isKindOfClass:NSArray.class] || [plan[@"rows"] count]==0 || [plan[@"rows"] count]>64) StageFail(5);
        NSMutableArray *indices=[NSMutableArray array];
        for(id row in plan[@"rows"]) {if(![row isKindOfClass:NSDictionary.class] || ![row[@"page"] isKindOfClass:NSNumber.class]) StageFail(5);[indices addObject:row[@"page"]];}
        return RunStage(data,nil,facts,indices,true,nil,nil,nil,nil,nil,nil,nil,plan,false,nil,nil,0,safePoint,loss);
    } catch(const StageFailure& f) {return StageError(error,f.code);}catch(...) {return StageError(error,4);}
    } @catch(NSException*) {return StageError(error,4);}
}
#endif
+ (NSData*)authorURIPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationIndex:(NSInteger)index uri:(NSString*)uri bounds:(NSArray<NSNumber*>*)bounds safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, nil, false
#if DEBUG
        , nil, nil, nil, nil
#endif
        , nil, safePoint, nil, nil, false, @{@"kind":@"uri", @"page":@(page), @"index":@(index), @"uri":uri, @"bounds":bounds});
    } catch (const StageFailure& f) { return StageError(error,f.code); } catch (...) { return StageError(error,4); }
    } @catch(NSException*) { return StageError(error,4); }
}
+ (NSData*)removeWebLinkPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationIndex:(NSInteger)index bounds:(NSArray<NSNumber*>*)bounds safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, nil, false
#if DEBUG
        , nil, nil, nil, nil
#endif
        , nil, safePoint, nil, nil, false, @{@"kind":@"removeWebLink", @"page":@(page), @"index":@(index), @"bounds":bounds});
    } catch (const StageFailure& f) { return StageError(error,f.code); } catch (...) { return StageError(error,4); }
    } @catch(NSException*) { return StageError(error,4); }
}
+ (NSData*)removeAttachmentPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationIndex:(NSInteger)index annotationObject:(NSInteger)object annotationGeneration:(NSInteger)generation bounds:(NSArray<NSNumber*>*)bounds safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, nil, false
#if DEBUG
        , nil, nil, nil, nil
#endif
        , nil, safePoint, nil, nil, false, @{@"kind":@"removeAttachment", @"page":@(page), @"index":@(index),
            @"object":@(object), @"generation":@(generation), @"bounds":bounds});
    } catch (const StageFailure& f) { return StageError(error,f.code); } catch (...) { return StageError(error,4); }
    } @catch(NSException*) { return StageError(error,4); }
}
+ (NSData*)authorXYZPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationIndex:(NSInteger)index targetPage:(NSInteger)target bounds:(NSArray<NSNumber*>*)bounds point:(NSArray<NSNumber*>*)point safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, nil, false
#if DEBUG
        , nil, nil, nil, nil
#endif
        , nil, safePoint, nil, nil, false, @{@"kind":@"xyz", @"page":@(page), @"index":@(index), @"target":@(target), @"bounds":bounds, @"point":point});
    } catch (const StageFailure& f) { return StageError(error,f.code); } catch (...) { return StageError(error,4); }
    } @catch(NSException*) { return StageError(error,4); }
}
+ (NSData*)authorFitPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationIndex:(NSInteger)index targetPage:(NSInteger)target bounds:(NSArray<NSNumber*>*)bounds safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, nil, false
#if DEBUG
        , nil, nil, nil, nil
#endif
        , nil, safePoint, nil, nil, false, @{@"kind":@"fit", @"page":@(page), @"index":@(index), @"target":@(target), @"bounds":bounds});
    } catch (const StageFailure& f) { return StageError(error,f.code); } catch (...) { return StageError(error,4); }
    } @catch(NSException*) { return StageError(error,4); }
}
+ (NSData*)authorAttachmentPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page fileName:(NSString*)name payload:(NSData*)payload bounds:(NSArray<NSNumber*>*)bounds safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, nil, false
#if DEBUG
        , nil, nil, nil, nil
#endif
        , nil, safePoint, nil, nil, false, @{@"kind":@"attachment", @"page":@(page), @"name":name, @"payload":payload, @"bounds":bounds});
    } catch (const StageFailure& f) { return StageError(error,f.code); } catch (...) { return StageError(error,4); }
    } @catch(NSException*) { return StageError(error,4); }
}
+ (NSData*)authorInfoPDF:(NSData*)data expectedFacts:(NSDictionary*)facts title:(NSString*)title author:(NSString*)author subject:(NSString*)subject keywords:(NSArray<NSString*>*)keywords safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, nil, false
#if DEBUG
        , nil, nil, nil, nil
#endif
        , nil, safePoint, nil, nil, false, @{@"kind":@"info", @"title":title ?: NSNull.null, @"author":author ?: NSNull.null, @"subject":subject ?: NSNull.null, @"keywords":keywords ?: NSNull.null});
    } catch (const StageFailure& f) { return StageError(error,f.code); } catch (...) { return StageError(error,4); }
    } @catch(NSException*) { return StageError(error,4); }
}
+ (LDUPdfSDKLinkIDs*)observeSDKLinkIDsPDF:(NSData*)data candidate:(NSData*)candidate safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {
        NSInteger code=0;LDUPdfSDKLinkIDs *observed=LDUPdfObserveSDKLinkIDs(data,candidate,safePoint,code);
        if(!observed) return StageError(error,code ? code : 4);return observed;
    } @catch(NSException*) {return StageError(error,4);}
}
+ (LDUPdfSDKReviewObservation*)observeSDKReviewPDF:(NSData*)data candidate:(NSData*)candidate page:(NSInteger)page annotationID:(NSString*)identity subtype:(NSString*)subtype bounds:(NSArray<NSNumber*>*)bounds metadata:(LDUPdfSDKReviewMetadata*)metadata safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {
        NSInteger code=0;auto observed=LDUPdfObserveSDKReview(data,candidate,page,identity,subtype,bounds,metadata,safePoint,code);
        if(!observed)return StageError(error,code?code:4);return observed;
    } @catch(NSException*){return StageError(error,4);}
}
+ (NSData*)applySDKReviewPDF:(NSData*)data expectedFacts:(NSDictionary*)facts candidate:(NSData*)candidate observation:(LDUPdfSDKReviewObservation*)observation page:(NSInteger)page annotationID:(NSString*)identity subtype:(NSString*)subtype bounds:(NSArray<NSNumber*>*)bounds metadata:(LDUPdfSDKReviewMetadata*)metadata safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {try {return RunStage(data,nil,facts,nil,false
#if DEBUG
        ,nil,nil,nil,nil
#endif
        ,nil,safePoint,nil,nil,false,@{@"kind":@"sdkReview",@"page":@(page),@"candidate":candidate,@"observation":observation,@"annotationID":identity,@"subtype":subtype,@"bounds":bounds,@"metadata":metadata ?: NSNull.null});
    }catch(const StageFailure& f){return StageError(error,f.code);}catch(...){return StageError(error,4);}}
    @catch(NSException*){return StageError(error,4);}
}
+ (NSData*)authorReviewAttachmentPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationID:(NSString*)identity fileName:(NSString*)name payload:(NSData*)payload bounds:(NSArray<NSNumber*>*)bounds safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {try {return RunStage(data,nil,facts,nil,false
#if DEBUG
        ,nil,nil,nil,nil
#endif
        ,nil,safePoint,nil,nil,false,@{@"kind":@"reviewAttachment",@"page":@(page),@"annotationID":identity,@"name":name,@"payload":payload,@"bounds":bounds});
    }catch(const StageFailure& f){return StageError(error,f.code);}catch(...){return StageError(error,4);}}
    @catch(NSException*){return StageError(error,4);}
}
+ (NSData*)reviewAppearancePDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationID:(NSString*)identity safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {try {return RunStage(data,nil,facts,nil,false
#if DEBUG
        ,nil,nil,nil,nil
#endif
        ,nil,safePoint,nil,nil,false,@{@"kind":@"reviewAppearance",@"page":@(page),@"annotationID":identity});
    }catch(const StageFailure& f){return StageError(error,f.code);}catch(...){return StageError(error,4);}}
    @catch(NSException*){return StageError(error,4);}
}
+ (NSData*)reviewAppearanceIndexPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationIndex:(NSInteger)index safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {try {return RunStage(data,nil,facts,nil,false
#if DEBUG
        ,nil,nil,nil,nil
#endif
        ,nil,safePoint,nil,nil,false,@{@"kind":@"reviewAppearanceIndex",@"page":@(page),@"index":@(index)});
    }catch(const StageFailure& f){return StageError(error,f.code);}catch(...){return StageError(error,4);}}
    @catch(NSException*){return StageError(error,4);}
}
+ (NSString*)reviewAppearanceTextPDF:(NSData*)data expectedFacts:(NSDictionary*)facts page:(NSInteger)page annotationIndex:(NSInteger)index safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {try {return RunStage(data,nil,facts,nil,false
#if DEBUG
        ,nil,nil,nil,nil
#endif
        ,nil,safePoint,nil,nil,false,@{@"kind":@"reviewAppearanceText",@"page":@(page),@"index":@(index)});
    }catch(const StageFailure& f){return StageError(error,f.code);}catch(...){return StageError(error,4);}}
    @catch(NSException*){return StageError(error,4);}
}
+ (LDUPdfSDKInkObservation*)observeSDKInkErasePDF:(NSData*)data candidate:(NSData*)candidate page:(NSInteger)page annotationIndices:(NSArray<NSNumber*>*)indices path:(NSArray<NSArray<NSNumber*>*>*)path radius:(double)radius safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {NSInteger code=0;auto observed=LDUPdfObserveSDKInkErase(data,candidate,page,indices,path,radius,safePoint,code);
        if(!observed)return StageError(error,code?code:4);return observed;
    }@catch(NSException*){return StageError(error,4);}
}
+ (NSData*)applySDKInkErasePDF:(NSData*)data expectedFacts:(NSDictionary*)facts candidate:(NSData*)candidate observation:(LDUPdfSDKInkObservation*)observation page:(NSInteger)page annotationIndices:(NSArray<NSNumber*>*)indices path:(NSArray<NSArray<NSNumber*>*>*)path radius:(double)radius safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try {try {return RunStage(data,nil,facts,nil,false
#if DEBUG
        ,nil,nil,nil,nil
#endif
        ,nil,safePoint,nil,nil,false,@{@"kind":@"sdkInkErase",@"page":@(page),@"candidate":candidate,@"observation":observation,@"indices":indices,@"path":path,@"radius":@(radius)});
    }catch(const StageFailure& f){return StageError(error,f.code);}catch(...){return StageError(error,4);}}
    @catch(NSException*){return StageError(error,4);}
}
#if DEBUG
+ (NSData*)applySDKLinkRawIDLossForQualificationPDF:(NSData*)data expectedFacts:(NSDictionary*)facts candidate:(NSData*)candidate observedIDs:(LDUPdfSDKLinkIDs*)observedIDs page:(NSInteger)page annotationIndex:(NSInteger)index change:(NSString*)change loss:(NSInteger)loss safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try {
        if(loss<1 || loss>4) StageFail(5);
        return RunStage(data,nil,facts,nil,false,nil,nil,nil,nil,nil,safePoint,nil,nil,false,
            @{@"kind":@"sdkLink",@"page":@(page),@"index":@(index),@"change":change,@"candidate":candidate,@"observedIDs":observedIDs,@"rawIDLoss":@(loss)});
    } catch(const StageFailure& f) {return StageError(error,f.code);}catch(...){return StageError(error,4);}
    } @catch(NSException*) {return StageError(error,4);}
}
#endif
+ (NSData*)applySDKLinkPDF:(NSData*)data expectedFacts:(NSDictionary*)facts candidate:(NSData*)candidate observedIDs:(LDUPdfSDKLinkIDs*)observedIDs page:(NSInteger)page annotationIndex:(NSInteger)index change:(NSString*)change safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, nil, false
#if DEBUG
        , nil, nil, nil, nil
#endif
        , nil, safePoint, nil, nil, false, @{@"kind":@"sdkLink", @"page":@(page), @"index":@(index), @"change":change, @"candidate":candidate, @"observedIDs":observedIDs});
    } catch (const StageFailure& f) { return StageError(error,f.code); } catch (...) { return StageError(error,4); }
    } @catch(NSException*) { return StageError(error,4); }
}
+ (NSDictionary*)inspectTextPDF:(NSData*)data expectedFacts:(NSDictionary*)facts pageIndex:(NSInteger)page
    binding:(NSString*)binding hit:(NSArray<NSNumber*>*)hit safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try {
        NSMutableDictionary* invocation = [@{@"page": @(page), @"binding": binding} mutableCopy];
        if (hit) invocation[@"hit"] = hit;
        return RunStage(data, nil, facts, nil, false
#if DEBUG
            , nil, nil, nil, nil
#endif
            , invocation, safePoint);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)editTextPDF:(NSData*)data expectedFacts:(NSDictionary*)facts pageIndex:(NSInteger)page
    binding:(NSString*)binding command:(NSDictionary*)command safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try {
        NSDictionary* invocation = @{@"page": @(page), @"binding": binding, @"command": command};
        return RunStage(data, nil, facts, @[@(page)], true
#if DEBUG
            , nil, nil, nil, nil
#endif
            , invocation, safePoint);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)editImageCheckedPDF:(NSData*)data expectedFacts:(NSDictionary*)facts packet:(NSDictionary*)packet safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data,nil,facts,@[packet[@"page"]],true
#if DEBUG
        , nil,nil,nil,nil
#endif
        , nil,nil,packet,nil,false,nil,safePoint);
    } catch(const StageFailure& f) {return StageError(error,f.code);}catch(...){return StageError(error,4);}
    } @catch(NSException*) {return StageError(error,4);}
}
#if DEBUG
+ (NSData*)editImageCheckedForQualificationPDF:(NSData*)data expectedFacts:(NSDictionary*)facts packet:(NSDictionary*)packet loss:(NSInteger)loss safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint entered:(void (NS_NOESCAPE ^)(void))entered error:(NSError**)error {
    @try { try { return RunStage(data,nil,facts,@[packet[@"page"]],true,entered,nil,nil,nil,nil,nil,packet,nil,false,nil,safePoint,loss);
    } catch(const StageFailure& f) {return StageError(error,f.code);}catch(...){return StageError(error,4);}
    } @catch(NSException*) {return StageError(error,4);}
}
#endif
+ (NSData*)editImagePDF:(NSData*)data expectedFacts:(NSDictionary*)facts packet:(NSDictionary*)packet error:(NSError**)error {
    @try { try {
        if (![packet[@"page"] isKindOfClass:NSNumber.class]) StageFail(5);
        return RunStage(data, nil, facts, @[packet[@"page"]], true
#if DEBUG
            , nil, nil, nil, nil
#endif
            , nil, nil, packet);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSDictionary*)presentationObjectsPDF:(NSData*)data error:(NSError**)error {
    @try { try {
        return RunStage(data, nil, nil, nil, false
#if DEBUG
            , nil, nil, nil, nil
#endif
            , nil, nil, nil, nil, true);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)presentationRewritePDF:(NSData*)data expectedFacts:(NSDictionary*)facts plan:(NSDictionary*)plan error:(NSError**)error {
    @try { try {
        if (![plan isKindOfClass:NSDictionary.class] || plan.count != 1 ||
            ![plan[@"rows"] isKindOfClass:NSArray.class] || [plan[@"rows"] count] == 0 || [plan[@"rows"] count] > 64) StageFail(5);
        NSMutableArray<NSNumber*>* indices = [NSMutableArray array];
        for (id row in plan[@"rows"]) {
            if (![row isKindOfClass:NSDictionary.class] || ![row[@"page"] isKindOfClass:NSNumber.class]) StageFail(5);
            [indices addObject:row[@"page"]];
        }
        return RunStage(data, nil, facts, indices, true
#if DEBUG
            , nil, nil, nil, nil
#endif
            , nil, nil, nil, plan);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
#if DEBUG
+ (NSData*)editTextRawLossForQualificationPDF:(NSData*)data expectedFacts:(NSDictionary*)facts pageIndex:(NSInteger)page binding:(NSString*)binding command:(NSDictionary*)command loss:(NSInteger)loss safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try { return RunStage(data,nil,facts,@[@(page)],true,nil,nil,nil,nil,
        @{@"page":@(page),@"binding":binding,@"command":command},safePoint,nil,nil,false,nil,nil,loss);
    } catch(const StageFailure& f) {return StageError(error,f.code);}catch(...){return StageError(error,4);}
    } @catch(NSException*) {return StageError(error,4);}
}
+ (NSDictionary*)inspectTextForQualificationPDF:(NSData*)data expectedFacts:(NSDictionary*)facts pageIndex:(NSInteger)page
    binding:(NSString*)binding hit:(NSArray<NSNumber*>*)hit safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint
    entered:(void (NS_NOESCAPE ^)(void))entered error:(NSError**)error {
    @try { try {
        NSMutableDictionary* invocation = [@{@"page": @(page), @"binding": binding} mutableCopy];
        if (hit) invocation[@"hit"] = hit;
        return RunStage(data, nil, facts, nil, false, entered, nil, nil, nil, invocation, safePoint);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)editImageForQualificationPDF:(NSData*)data expectedFacts:(NSDictionary*)facts packet:(NSDictionary*)packet
    entered:(void (NS_NOESCAPE ^)(void))entered error:(NSError**)error {
    @try { try {
        if (![packet[@"page"] isKindOfClass:NSNumber.class]) StageFail(5);
        return RunStage(data, nil, facts, @[packet[@"page"]], true, entered, nil, nil, nil, nil, nil, packet);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
#endif
+ (NSArray<NSData*>*)transformPages:(NSArray<LDUPdfPageInput*>*)inputs plans:(NSArray<LDUPdfPagePlan*>*)plans
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try {
        if (inputs.count == 0 || inputs.count > 8 || !safePoint) StageFail(5);
        return RunStage(inputs[0].bytes, nil, nil, nil, false
#if DEBUG
            , nil, nil, nil, nil
#endif
            , nil, nil, nil, nil, false, nil, nil
#if DEBUG
            , 0
#endif
            , nil
#if DEBUG
            , 0
#endif
            , inputs, plans, safePoint);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (__unused NSException* exception) { return StageError(error, 4); }
}
+ (NSArray<NSData*>*)transformPagesConserving:(NSArray<LDUPdfPageInput*>*)inputs plans:(NSArray<LDUPdfPagePlan*>*)plans
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError**)error {
    @try { try {
        if (inputs.count == 0 || inputs.count > 8 || !safePoint) StageFail(5);
        return RunStage(inputs[0].bytes, nil, nil, nil, false
#if DEBUG
            , nil, nil, nil, nil
#endif
            , nil, nil, nil, nil, false, nil, nil
#if DEBUG
            , 0
#endif
            , nil
#if DEBUG
            , 0
#endif
            , inputs, plans, safePoint, true);
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (__unused NSException* exception) { return StageError(error, 4); }
}
+ (NSDictionary*)inspectPDF:(NSData*)data password:(NSString*)password error:(NSError**)error {
    @try { try { return RunStage(data, password, nil, nil, false); }
        catch (const StageFailure& failure) { return StageError(error, failure.code); }
        catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)rewritePDF:(NSData*)data password:(NSString*)password expectedFacts:(NSDictionary*)facts indices:(NSArray<NSNumber*>*)indices error:(NSError**)error {
    @try { try { return RunStage(data, password, facts, indices, true); }
        catch (const StageFailure& failure) { return StageError(error, failure.code); }
        catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
#if DEBUG
+ (NSDictionary*)prepareSelectedStructuralPDF:(NSData*)data pageIndex:(NSInteger)pageIndex
    annotationIDs:(NSArray<NSString*>*)annotationIDs error:(NSError**)error {
    // Same process-global native owner as RunStage, OCR and edit probes. The
    // qpdf helper owns only local graphs, never initializes/tears down PDFium.
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    return LDUPdfPrepareSelectedStructural(data, pageIndex, annotationIDs, error);
}
+ (NSData*)composeSelectedAppearancePDF:(NSData*)data overlay:(NSData*)overlay pageIndex:(NSInteger)pageIndex
    expectedFacts:(NSDictionary*)facts error:(NSError**)error {
    @try { try {
        if (!overlay) StageFail(4);
        return RunStage(data, nil, facts, @[@(pageIndex)], true, nil, nil, overlay, @(pageIndex));
    } catch (const StageFailure& failure) { return StageError(error, failure.code); }
      catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
      catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)editOCRTextForQualificationPDF:(NSData*)data old:(NSString*)oldText replacement:(NSString*)replacement error:(NSError**)error {
    @try { try { return EditOCRText(data, oldText, replacement); }
        catch (const StageFailure& failure) { return StageError(error, failure.code); }
        catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)finishEditableOCRPDF:(NSData*)data masksByPage:(NSArray<NSArray<NSArray<NSNumber*>*>*>*)masksByPage error:(NSError**)error {
    const char* gate = "entry";
    @try { try { return FinishEditableOCR(data, masksByPage, &gate); }
        catch (const StageFailure& failure) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdfNativeStage" code:failure.code
                userInfo:@{@"LDUPdfOCRFinishGate": [NSString stringWithUTF8String:gate]}];
            return nil;
        }
        catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)editProbePDF:(NSData*)data expectedFacts:(NSDictionary*)facts mode:(NSString*)mode error:(NSError**)error {
    @try { try { return RunStage(data, nil, facts, @[@0], true, nil, mode); }
        catch (const StageFailure& failure) { return StageError(error, failure.code); }
        catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSUInteger)probeFontFile2Before:(NSData*)before after:(NSData*)after {
    @try { try {
        const NSUInteger facts = ProbeFontFile2(static_cast<const uint8_t*>(before.bytes), before.length,
            static_cast<const uint8_t*>(after.bytes), after.length);
        LogFontProbe(facts);
        const NSUInteger containerFacts = DiagnoseFontContainer(static_cast<const uint8_t*>(before.bytes), before.length,
            static_cast<const uint8_t*>(after.bytes), after.length);
        return facts | containerFacts;
    } catch (...) { return 0; } } @catch (NSException* exception) { return 0; }
}
+ (BOOL)fontFile2ProbeSyntheticCheck {
    @try { try { return FontProbeSyntheticCheck() && FontContainerClassificationSyntheticCheck() &&
        FontExactPreservationSyntheticCheck() && UndeclaredLengthDelimiterSyntheticCheck(); } catch (...) { return NO; } }
    @catch (NSException* exception) { return NO; }
}
+ (NSArray<NSArray*>*)fontFile2ContainerRegressionCases {
    @try { try { return FontContainerRegressionCases(); } catch (...) { return @[]; } }
    @catch (NSException* exception) { return @[]; }
}
+ (NSData*)rewriteForQualificationPDF:(NSData*)data password:(NSString*)password expectedFacts:(NSDictionary*)facts
    indices:(NSArray<NSNumber*>*)indices entered:(void (NS_NOESCAPE ^)(void))entered error:(NSError**)error {
    @try { try { return RunStage(data, password, facts, indices, true, entered); }
        catch (const StageFailure& failure) { return StageError(error, failure.code); }
        catch (const Failure& failure) { return StageError(error, static_cast<NSInteger>(failure.code)); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
#endif
+ (NSData *)mutateCommentsPDF:(NSData *)source selection:(NSArray<NSArray *> *)selection
    visible:(NSNumber *)visible safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError **)error {
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    return LDUPdfMutateSelectedComments(source, selection, visible, safePoint, error);
}
+ (NSData*)normalizeGeneratedOutlinePDF:(NSData*)data nativePreorder:(NSArray<NSArray*>*)nativePreorder error:(NSError**)error {
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    return LDUPdfNormalizeGeneratedOutlineLinks(data, nativePreorder, error);
}
+ (NSData *)applyGeneratedOutlinePDF:(NSData *)source candidate:(NSData *)candidate
    beforePreorder:(NSArray<NSArray *> *)beforePreorder afterPreorder:(NSArray<NSArray *> *)afterPreorder
    operationKind:(NSString *)operationKind selectedID:(NSString *)selectedID error:(NSError **)error {
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    return LDUPdfApplyGeneratedOutlineEdits(source, candidate, beforePreorder,
        afterPreorder, operationKind, selectedID, error);
}
+ (NSData*)readerPreservationPDF:(NSData*)data error:(NSError**)error {
    @try { try { return IndependentInventory(data, nil, true); }
        catch (const StageFailure& failure) { return StageError(error, failure.code); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)preservationPDF:(NSData*)data password:(NSString*)password error:(NSError**)error {
    @try { try { return IndependentInventory(data, password); }
        catch (const StageFailure& failure) { return StageError(error, failure.code); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
+ (NSData*)applyPreservationDocument:(CGPDFDocumentRef)document byteCount:(NSUInteger)byteCount error:(NSError**)error {
    @try {
        try {
            if (byteCount == 0 || byteCount > kOutputLimit) StageFail(2);
            if (!CGPDFDocumentIsUnlocked(document)) StageFail(6);
            return DocumentInventory(document, CGInventory::Mode::protectionApply);
        } catch (const StageFailure& failure) { return StageError(error, failure.code); }
        catch (...) { return StageError(error, 4); }
    } @catch (NSException* exception) { return StageError(error, 4); }
}
#if DEBUG
+ (NSData *)perturbReaderOutlineQualificationPDF:(NSData *)data mode:(NSString *)mode error:(NSError **)error {
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    return LDUPdfPerturbReaderOutlineQualification(data, mode, error);
}
#endif
@end

@implementation LDUPdfNativeStage (ReaderDisplay)
+ (NSDictionary *)readerDisplayOverlayPDF:(NSData *)data pageIndex:(NSInteger)pageIndex error:(NSError **)error {
    auto& process = Process(); std::lock_guard<std::mutex> lock(process.mutex);
    return LDUPdfReaderDisplayOverlay(data, pageIndex, error);
}
@end
