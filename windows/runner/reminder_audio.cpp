#include "reminder_audio.h"
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mfmediaengine.h>
#include <mmsystem.h>
#include <wrl.h>
#include <comdef.h>
#include <atomic>
#include <algorithm>
#include <cwctype>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <future>
#include <mutex>
#include <thread>
using Microsoft::WRL::ComPtr;
using namespace winrt::Windows::Data::Json;
namespace {
using Clock=std::chrono::steady_clock;
struct AudioEvents : Microsoft::WRL::RuntimeClass<Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,IMFMediaEngineNotify> {
  std::atomic<bool> ready{false},playing{false};
  std::atomic<HRESULT> error{S_OK};
  HRESULT STDMETHODCALLTYPE EventNotify(DWORD event,DWORD_PTR first,DWORD second) override {
    if(event==MF_MEDIA_ENGINE_EVENT_CANPLAY)ready=true;
    if(event==MF_MEDIA_ENGINE_EVENT_PLAYING)playing=true;
    if(event==MF_MEDIA_ENGINE_EVENT_PAUSE||event==MF_MEDIA_ENGINE_EVENT_ENDED)playing=false;
    if(event==MF_MEDIA_ENGINE_EVENT_ERROR){error=second?static_cast<HRESULT>(second):E_FAIL;playing=false;}
    (void)first;return S_OK;
  }
};
bool StrongAudioActive(){auto event=OpenEventW(SYNCHRONIZE,FALSE,L"Local\\OrbitStrongAudioActive");if(!event)return false;bool active=WaitForSingleObject(event,0)==WAIT_OBJECT_0;CloseHandle(event);return active;}
bool AudioFileExists(const std::wstring& path) {
  std::error_code error;
  return std::filesystem::is_regular_file(path, error);
}
struct PreviewState {
  std::mutex mutex;
  std::atomic<uint64_t> generation{0};
  std::thread thread;
  uint64_t Reserve() { return ++generation; }

  // The channel reserves requests in order. Validation and stop work can run
  // in any order. Only the current request may touch the playback thread.
  HRESULT Stop(uint64_t request) {
    std::lock_guard<std::mutex> guard(mutex);
    if (request != generation) return S_FALSE;
    if (thread.joinable()) thread.join();
    return S_OK;
  }

  template <typename Play>
  HRESULT Start(uint64_t request, const std::function<HRESULT()>& validate, Play play) {
    if (request != generation) return E_ABORT;
    const HRESULT status = validate();
    std::lock_guard<std::mutex> guard(mutex);
    if (request != generation) return E_ABORT;
    if (thread.joinable()) thread.join();
    if (request != generation) return E_ABORT;
    if (FAILED(status)) return status;
    thread = std::thread(std::move(play));
    return S_OK;
  }

  ~PreviewState() { Stop(Reserve()); }
};
// Detached validation requests retain the state through window destruction.
const auto preview = std::make_shared<PreviewState>();
}
struct ReminderAudioPlayer::Impl {
  ComPtr<IMFMediaEngine> engine;
  ComPtr<AudioEvents> events;
  std::wstring pendingWave;
  bool started=false,mf=false,wave=false,heard=false;
  HRESULT failure=S_OK;
  Clock::time_point began;
};
ReminderAudioPlayer::ReminderAudioPlayer():impl_(std::make_unique<Impl>()){}
ReminderAudioPlayer::~ReminderAudioPlayer(){Stop();}
void ReminderAudioPlayer::Stop(){
  impl_->pendingWave.clear();
  if(impl_->engine){impl_->engine->Pause();impl_->engine->Shutdown();impl_->engine.Reset();}
  impl_->events.Reset();if(impl_->wave)PlaySoundW(nullptr,nullptr,0);impl_->wave=false;
  if(impl_->mf){MFShutdown();impl_->mf=false;}impl_->started=false;impl_->heard=false;impl_->failure=S_OK;
}
HRESULT ReminderAudioPlayer::Start(const std::wstring& path,bool loop){
  Stop();impl_->began=Clock::now();
  if(!AudioFileExists(path))return impl_->failure=HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
  HRESULT hr=MFStartup(MF_VERSION);impl_->mf=SUCCEEDED(hr);
  ComPtr<IMFMediaEngineClassFactory> factory;ComPtr<IMFAttributes> attributes;
  if(SUCCEEDED(hr))hr=CoCreateInstance(CLSID_MFMediaEngineClassFactory,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&factory));
  impl_->events=Microsoft::WRL::Make<AudioEvents>();
  if(SUCCEEDED(hr))hr=MFCreateAttributes(&attributes,1);
  if(SUCCEEDED(hr))hr=attributes->SetUnknown(MF_MEDIA_ENGINE_CALLBACK,impl_->events.Get());
  if(SUCCEEDED(hr))hr=factory->CreateInstance(MF_MEDIA_ENGINE_AUDIOONLY,attributes.Get(),&impl_->engine);
  if(SUCCEEDED(hr))hr=impl_->engine->SetLoop(loop?TRUE:FALSE);
  if(SUCCEEDED(hr))hr=impl_->engine->SetSource(_bstr_t(path.c_str()));
  if(SUCCEEDED(hr))hr=impl_->engine->Load();
  if(FAILED(hr)) {
    Stop();auto extension=std::filesystem::path(path).extension().wstring();std::transform(extension.begin(),extension.end(),extension.begin(),[](wchar_t c){return static_cast<wchar_t>(std::towlower(c));});
    if (extension == L".wav") {
      // Loading may have outlived a preview request. Defer its audible
      // fallback until the playback loop checks the generation again.
      if (!loop) {
        impl_->pendingWave = path;
        return S_OK;
      }
      if (PlaySoundW(path.c_str(), nullptr, SND_FILENAME | SND_ASYNC | SND_NODEFAULT | SND_LOOP)) {
        impl_->wave = true;
        return S_OK;
      }
    }
    impl_->failure=hr;
  }
  return hr;
}
HRESULT ReminderAudioPlayer::StartWave(const std::wstring& path,bool loop){
  Stop();if(!AudioFileExists(path))return impl_->failure=HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
  if(PlaySoundW(path.c_str(),nullptr,SND_FILENAME|SND_ASYNC|SND_NODEFAULT|(loop?SND_LOOP:0))){impl_->wave=true;return S_OK;}
  return impl_->failure=E_FAIL;
}
void ReminderAudioPlayer::Tick(){
  if (!impl_->pendingWave.empty()) {
    impl_->wave = PlaySoundW(impl_->pendingWave.c_str(), nullptr,
                             SND_FILENAME | SND_ASYNC | SND_NODEFAULT) != FALSE;
    impl_->pendingWave.clear();
    if (!impl_->wave) impl_->failure = E_FAIL;
    return;
  }
  if(!impl_->engine)return;
  auto error=impl_->events->error.load();if(FAILED(error)){impl_->failure=error;return;}
  if(!impl_->started&&impl_->events->ready){impl_->failure=impl_->engine->Play();impl_->started=SUCCEEDED(impl_->failure);}
  if(Playing())impl_->heard=true;
  if(!impl_->heard&&Clock::now()-impl_->began>std::chrono::seconds(5))impl_->failure=HRESULT_FROM_WIN32(ERROR_TIMEOUT);
}
bool ReminderAudioPlayer::Playing() const{return impl_->wave||(impl_->events&&impl_->events->playing);}
HRESULT ReminderAudioPlayer::Error() const{return impl_->failure;}
std::wstring SystemReminderSound(int number){wchar_t root[MAX_PATH];GetWindowsDirectoryW(root,MAX_PATH);wchar_t file[32];swprintf_s(file,L"\\Media\\Alarm%02d.wav",std::clamp(number,1,10));auto path=std::wstring(root)+file;
  if(!AudioFileExists(path))path=std::wstring(root)+L"\\Media\\Windows Notify System Generic.wav";return path;
}
HRESULT ValidateReminderAudio(const std::wstring& path){
  if(!AudioFileExists(path))return HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
  std::error_code error;
  const auto size = std::filesystem::file_size(path, error);
  if (error) return HRESULT_FROM_WIN32(error.value());
  if(size==0||size>5*1024*1024)return E_INVALIDARG;
  HRESULT hr=MFStartup(MF_VERSION);if(FAILED(hr))return hr;
  ComPtr<IMFSourceReader> reader;ComPtr<IMFMediaType> type;
  hr=MFCreateSourceReaderFromURL(path.c_str(),nullptr,&reader);
  if(SUCCEEDED(hr))hr=reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS),FALSE);
  if(SUCCEEDED(hr))hr=reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM),TRUE);
  if(SUCCEEDED(hr))hr=MFCreateMediaType(&type);
  if(SUCCEEDED(hr))hr=type->SetGUID(MF_MT_MAJOR_TYPE,MFMediaType_Audio);
  if(SUCCEEDED(hr))hr=type->SetGUID(MF_MT_SUBTYPE,MFAudioFormat_PCM);
  if(SUCCEEDED(hr))hr=reader->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM),nullptr,type.Get());
  bool decoded=false;
  for(int attempt=0;SUCCEEDED(hr)&&!decoded&&attempt<64;++attempt){DWORD stream=0,flags=0;LONGLONG at=0;ComPtr<IMFSample> sample;hr=reader->ReadSample(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM),0,&stream,&flags,&at,&sample);decoded=sample!=nullptr;if(flags&MF_SOURCE_READERF_ENDOFSTREAM)break;}
  reader.Reset();type.Reset();MFShutdown();return FAILED(hr)?hr:decoded?S_OK:MF_E_INVALIDMEDIATYPE;
}
namespace {
HRESULT StartPreview(PreviewState& state, uint64_t request, JsonObject settings) {
  if (request != state.generation) return E_ABORT;
  if (StrongAudioActive()) return HRESULT_FROM_WIN32(ERROR_BUSY);
  auto sound = settings.GetNamedObject(L"sound", settings);
  const auto path = sound.GetNamedString(L"kind", L"system") == L"file"
      ? std::wstring(sound.GetNamedString(L"value").c_str())
      : SystemReminderSound(static_cast<int>(settings.GetNamedNumber(L"windowsSound", 1)));
  std::promise<HRESULT> result;
  auto ready = result.get_future();
  auto play = [&state, request, path, result = std::move(result)]() mutable {
    const HRESULT initialized = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    bool reported = false;
    HRESULT hr = initialized;
    try {
      if (SUCCEEDED(hr) && request == state.generation && !StrongAudioActive()) {
        ReminderAudioPlayer player;
        hr = player.Start(path, false);
        const auto until = Clock::now() + std::chrono::seconds(10);
        while (SUCCEEDED(hr) && Clock::now() < until &&
               request == state.generation && !StrongAudioActive()) {
          player.Tick();
          hr = player.Error();
          if (!reported && player.Playing()) {
            result.set_value(S_OK);
            reported = true;
          }
          std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
      }
    } catch (...) {
      hr = E_FAIL;
    }
    if (!reported) result.set_value(FAILED(hr) ? hr : E_ABORT);
    if (SUCCEEDED(initialized)) CoUninitialize();
  };
  const HRESULT status = state.Start(request, [&] { return ValidateReminderAudio(path); },
                                     std::move(play));
  if (FAILED(status)) return status;
  // Keep the mutex free for stop and replacement while waiting for playback.
  if (ready.wait_for(std::chrono::seconds(6)) != std::future_status::ready) {
    const auto next = request + 1;
    state.generation.compare_exchange_strong(request, next);
    return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
  }
  return request == state.generation ? ready.get() : E_ABORT;
}
}

std::function<HRESULT(JsonObject)> ReserveReminderPreview(bool stop) {
  return [state = preview, request = preview->Reserve(), stop](JsonObject settings) {
    return stop ? state->Stop(request) : StartPreview(*state, request, settings);
  };
}

void StopReminderPreview() { preview->Stop(preview->Reserve()); }
HRESULT PreviewReminderAudio(JsonObject settings) {
  return ReserveReminderPreview(false)(settings);
}

bool RunReminderPreviewSelfTest() {
  // Inject command arrivals inside A's validation, before it can install a
  // thread. A completed but unjoined B is enough to reproduce the old crash.
  std::atomic<int> plays{0};
  PreviewState state;
  auto play = [&] { ++plays; };
  bool replaced = false;
  const auto stale = state.Start(state.Reserve(), [&] {
    const auto stop = state.Reserve();
    if (state.Stop(stop) != S_OK) return E_FAIL;
    const auto b = state.Reserve();
    replaced = state.Start(b, [] { return S_OK; }, play) == S_OK &&
               state.Stop(stop) == S_FALSE && state.thread.joinable();
    return S_OK;
  }, play);
  if (!replaced || stale != E_ABORT) return false;
  if (state.Start(state.Reserve(), [] { return S_OK; }, play) != S_OK) return false;
  const auto cancelled = state.Start(state.Reserve(), [&] {
    return state.Stop(state.Reserve());
  }, play);
  return cancelled == E_ABORT && !state.thread.joinable() && plays == 2;
}
void SetReminderAudioActive(bool active){static HANDLE event=CreateEventW(nullptr,TRUE,FALSE,L"Local\\OrbitStrongAudioActive");if(event){if(active)SetEvent(event);else ResetEvent(event);}}
int RunReminderAudioSelfTest(const std::wstring& path){CoInitializeEx(nullptr,COINIT_MULTITHREADED);int result=1;auto valid=ValidateReminderAudio(path);if(SUCCEEDED(valid)){ReminderAudioPlayer player;if(SUCCEEDED(player.Start(path,true))){auto until=Clock::now()+std::chrono::seconds(3);while(Clock::now()<until){player.Tick();if(player.Playing()){result=0;break;}if(FAILED(player.Error()))break;std::this_thread::sleep_for(std::chrono::milliseconds(20));}player.Stop();if(player.Playing())result=1;}}CoUninitialize();return result;}
