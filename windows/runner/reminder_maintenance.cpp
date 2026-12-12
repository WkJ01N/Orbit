#include <winrt/Windows.Data.Json.h>
#include "reminder_maintenance.h"
#include "reminder_audio.h"
#include "strong_reminders.h"
#include <flutter/standard_method_codec.h>
#include <taskschd.h>
#include <comdef.h>
#include <wrl/client.h>
#include <algorithm>
#include <string>
#include <ctime>
#include <thread>
#include <functional>
#include <winrt/Windows.UI.Notifications.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>

using Microsoft::WRL::ComPtr;

std::function<HRESULT(winrt::Windows::Data::Json::JsonObject)>
ReserveReminderPreview(bool stop);

namespace {
template <typename Read>
std::wstring ReadExecutablePath(Read read) {
  constexpr DWORD limit = 32768;
  for (DWORD capacity = MAX_PATH; ; capacity = std::min(limit, capacity * 2)) {
    std::wstring path(capacity, L'\0');
    const DWORD size = read(nullptr, path.data(), capacity);
    if (!size) {
      const DWORD error = GetLastError();
      throw winrt::hresult_error(HRESULT_FROM_WIN32(error ? error : ERROR_BAD_PATHNAME));
    }
    if (size < capacity) {
      path.resize(size);
      return path;
    }
    if (capacity == limit) {
      throw winrt::hresult_error(HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER));
    }
  }
}

std::wstring ActivationCommand(const std::wstring& executable) {
  return L"\"" + executable + L"\" --notification-action";
}
}

std::wstring ExecutablePath() {
  return ReadExecutablePath(GetModuleFileNameW);
}

bool RunReminderPathSelfTest() {
  std::wstring path = L"C:\\Program Files\\";
  while (path.size() <= MAX_PATH) path += L"课程 提醒\\";
  path += L"orbit.exe";
  auto executable = ReadExecutablePath([&](HMODULE, wchar_t* buffer, DWORD capacity) {
    const auto count = std::min(capacity, static_cast<DWORD>(path.size()));
    path.copy(buffer, count);
    return count;
  });
  if (executable != path || ActivationCommand(executable) !=
      L"\"" + path + L"\" --notification-action") return false;
  try {
    ReadExecutablePath([](HMODULE, wchar_t*, DWORD capacity) { return capacity; });
  } catch (const winrt::hresult_error& error) {
    return error.code() == HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER);
  }
  return false;
}

namespace {
HRESULT RegisterMaintenance() {
  const auto executable = ExecutablePath();
  const auto command = ActivationCommand(executable);
  HKEY key = nullptr;
  const wchar_t* registry = L"Software\\Classes\\CLSID\\{7f8d9c2a-4b1e-4f6a-9c3d-2e1f0a9b8c7d}\\LocalServer32";
  auto status = RegCreateKeyExW(HKEY_CURRENT_USER, registry, 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, nullptr);
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  status = RegSetValueExW(key, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE*>(command.c_str()), static_cast<DWORD>((command.size()+1)*sizeof(wchar_t)));
  RegCloseKey(key);
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  ComPtr<ITaskService> service;
  HRESULT hr = CoCreateInstance(CLSID_TaskScheduler, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&service));
  if (FAILED(hr)) return hr;
  hr = service->Connect(_variant_t(),_variant_t(),_variant_t(),_variant_t());
  if (FAILED(hr)) return hr;
  ComPtr<ITaskFolder> folder;
  hr = service->GetFolder(_bstr_t(L"\\"), &folder);
  if (FAILED(hr)) return hr;
  ComPtr<ITaskDefinition> task;
  hr = service->NewTask(0,&task);
  if (FAILED(hr)) return hr;
  ComPtr<ITaskSettings> settings;
  if (FAILED(hr = task->get_Settings(&settings))) return hr;
  if (FAILED(hr = settings->put_Hidden(VARIANT_TRUE))) return hr;
  if (FAILED(hr = settings->put_WakeToRun(VARIANT_FALSE))) return hr;
  if (FAILED(hr = settings->put_StartWhenAvailable(VARIANT_TRUE))) return hr;
  if (FAILED(hr = settings->put_DisallowStartIfOnBatteries(VARIANT_FALSE))) return hr;
  if (FAILED(hr = settings->put_StopIfGoingOnBatteries(VARIANT_FALSE))) return hr;
  if (FAILED(hr = settings->put_MultipleInstances(TASK_INSTANCES_IGNORE_NEW))) return hr;
  if (FAILED(hr = settings->put_ExecutionTimeLimit(_bstr_t(L"PT10M")))) return hr;
  ComPtr<IPrincipal> principal;
  if (FAILED(hr = task->get_Principal(&principal))) return hr;
  wchar_t username[256]; DWORD length=256;
  if (!GetUserNameW(username,&length)) return HRESULT_FROM_WIN32(GetLastError());
  if (FAILED(hr = principal->put_UserId(_bstr_t(username)))) return hr;
  if (FAILED(hr = principal->put_LogonType(TASK_LOGON_INTERACTIVE_TOKEN))) return hr;
  if (FAILED(hr = principal->put_RunLevel(TASK_RUNLEVEL_LUA))) return hr;
  ComPtr<ITriggerCollection> triggers;
  if (FAILED(hr = task->get_Triggers(&triggers))) return hr;
  ComPtr<ITrigger> time_trigger;
  if (FAILED(hr = triggers->Create(TASK_TRIGGER_TIME,&time_trigger))) return hr;
  SYSTEMTIME now; GetLocalTime(&now);
  wchar_t boundary[64];
  swprintf_s(boundary,L"%04u-%02u-%02uT%02u:%02u:%02u",now.wYear,now.wMonth,now.wDay,now.wHour,now.wMinute,now.wSecond);
  if (FAILED(hr = time_trigger->put_StartBoundary(_bstr_t(boundary)))) return hr;
  ComPtr<IRepetitionPattern> repetition;
  if (FAILED(hr = time_trigger->get_Repetition(&repetition))) return hr;
  if (FAILED(hr = repetition->put_Interval(_bstr_t(L"PT15M")))) return hr;
  ComPtr<ITrigger> logon_base;
  if (FAILED(hr = triggers->Create(TASK_TRIGGER_LOGON,&logon_base))) return hr;
  ComPtr<ILogonTrigger> logon;
  if (FAILED(hr = logon_base.As(&logon))) return hr;
  if (FAILED(hr = logon->put_UserId(_bstr_t(username)))) return hr;
  ComPtr<IActionCollection> actions;
  if (FAILED(hr = task->get_Actions(&actions))) return hr;
  ComPtr<IAction> action;
  if (FAILED(hr = actions->Create(TASK_ACTION_EXEC,&action))) return hr;
  ComPtr<IExecAction> exec;
  if (FAILED(hr = action.As(&exec))) return hr;
  if (FAILED(hr = exec->put_Path(_bstr_t(executable.c_str())))) return hr;
  if (FAILED(hr = exec->put_Arguments(_bstr_t(L"--reminder-maintenance")))) return hr;
  const auto directory = executable.substr(0, executable.find_last_of(L"\\"));
  if (FAILED(hr = exec->put_WorkingDirectory(_bstr_t(directory.c_str())))) return hr;
  ComPtr<IRegisteredTask> registered;
  const std::wstring task_name=L"Orbit Reminder Maintenance "+std::wstring(username);
  return folder->RegisterTaskDefinition(_bstr_t(task_name.c_str()),task.Get(),TASK_CREATE_OR_UPDATE,
    _variant_t(username),_variant_t(),TASK_LOGON_INTERACTIVE_TOKEN,_variant_t(L""),&registered);
}
}

winrt::Windows::Data::Json::IJsonValue AudioArgument(const flutter::EncodableValue& value) {
  using namespace winrt::Windows::Data::Json;
  if(auto text=std::get_if<std::string>(&value))return JsonValue::CreateStringValue(winrt::to_hstring(*text));
  if(auto number=std::get_if<int32_t>(&value))return JsonValue::CreateNumberValue(*number);
  if(auto number=std::get_if<int64_t>(&value))return JsonValue::CreateNumberValue(static_cast<double>(*number));
  if(auto flag=std::get_if<bool>(&value))return JsonValue::CreateBooleanValue(*flag);
  if(auto map=std::get_if<flutter::EncodableMap>(&value)){JsonObject result;for(auto& entry:*map)if(auto key=std::get_if<std::string>(&entry.first))result.SetNamedValue(winrt::to_hstring(*key),AudioArgument(entry.second));return result;}
  return JsonValue::CreateNullValue();
}
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> CreateReminderMaintenanceChannel(flutter::BinaryMessenger* messenger,HWND window,std::function<void()> finish_headless) {
  auto channel=std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(messenger,
    "com.must.orbit.orbit/windows_reminders",&flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([window,finish_headless](const auto& call, auto result) {
    if(call.method_name()=="validateAudio"||call.method_name()=="previewSound"||call.method_name()=="stopPreview") {
      // Reserve on the platform thread, before the detached workers can race.
      const bool stop = call.method_name() == "stopPreview";
      std::function<HRESULT(winrt::Windows::Data::Json::JsonObject)> preview;
      if (call.method_name() != "validateAudio") {
        preview = ReserveReminderPreview(stop);
      }
      // StandardMethodCodec wraps a missing argument in an EncodableValue
      // containing null. A stop must still join its thread on page disposal.
      auto argument = !stop && call.arguments()
          ? AudioArgument(*call.arguments()).Stringify() : winrt::hstring(L"{}");
      std::thread([preview=std::move(preview),argument,window,result=std::move(result)]() mutable {
        CoInitializeEx(nullptr,COINIT_MULTITHREADED);HRESULT hr=S_OK;
        try{auto data=winrt::Windows::Data::Json::JsonObject::Parse(argument);
          hr = preview ? preview(data) : ValidateReminderAudio(data.GetNamedString(L"path").c_str());
        }catch(const winrt::hresult_error& error){hr=error.code();}catch(...){hr=E_FAIL;}CoUninitialize();
        auto completion=new std::function<void()>([result=std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(std::move(result)),hr](){if(FAILED(hr))result->Error("audio_invalid",std::to_string(hr));else result->Success();});
        if(!PostMessageW(window,WM_APP+51,0,reinterpret_cast<LPARAM>(completion)))delete completion;
      }).detach();return;
    }

    if(call.method_name().rfind("deadlineStrong",0)==0 || call.method_name().rfind("strong",0)==0 || call.method_name()=="scheduleStrong" || call.method_name()=="scheduleStrongBatch" || call.method_name()=="cancelStrongScheduled" || call.method_name()=="stopStrongTests") {
        std::string argument;
        std::optional<std::string> session_id;
        if(call.arguments()) {
          if(auto text=std::get_if<std::string>(call.arguments())) {
            if(call.method_name()!="strongAnswer")argument=*text;
          }
          else if(auto map=std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto session=map->find(flutter::EncodableValue("sessionId"));
            if(session!=map->end()) {
              auto id=std::get_if<std::string>(&session->second);
              if(!id || id->empty()) {
                result->Error("strong_native","Invalid strong reminder session");
                return;
              }
              session_id=*id;
            }
            auto ids=map->find(flutter::EncodableValue("ids"));
            if(ids!=map->end())if(auto list=std::get_if<flutter::EncodableList>(&ids->second)){
              winrt::Windows::Data::Json::JsonArray values;
              for(auto value:*list)if(auto eventId=std::get_if<std::string>(&value))values.Append(winrt::Windows::Data::Json::JsonValue::CreateStringValue(winrt::to_hstring(*eventId)));
              argument=winrt::to_string(values.Stringify());
            }
            auto found=map->find(flutter::EncodableValue("answer"));if(found!=map->end()) {
              if(auto n=std::get_if<int32_t>(&found->second))argument=std::to_string(*n);
              else if(auto wideNumber=std::get_if<int64_t>(&found->second))argument=std::to_string(*wideNumber);
            }
          }
        }
      const auto command=call.method_name();
      std::thread([command,argument,session_id,window,result=std::move(result)]() mutable {
        CoInitializeEx(nullptr,COINIT_MULTITHREADED);
        std::string state,error;
        try { state=StrongCommand(command,argument,session_id); }
        catch(const std::exception& e){error=e.what();}
        catch(...){error="Strong reminder operation failed";}
        CoUninitialize();
        auto completion=new std::function<void()>([result=std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(std::move(result)),state,error]() {
          if(!error.empty()) result->Error("strong_native",error);
          else if(state.empty())result->Success();else result->Success(flutter::EncodableValue(state));
        });
        if(!PostMessageW(window,WM_APP+51,0,reinterpret_cast<LPARAM>(completion)))delete completion;
      }).detach();
      return;
    }
    if(call.method_name()=="finishHeadless") {finish_headless();result->Success();return;}
    if (call.method_name()=="registerMaintenance" || call.method_name()=="deliveredIds" || call.method_name()=="notificationsEnabled") {
      const auto operation=call.method_name();
      std::thread([operation,window,result=std::move(result)]() mutable {
        CoInitializeEx(nullptr,COINIT_MULTITHREADED);
        HRESULT hr=S_OK;
        flutter::EncodableList delivered;
        bool notifications_enabled = false;
        try {
          if(operation=="registerMaintenance") hr=RegisterMaintenance();
          else if(operation=="notificationsEnabled") {
            notifications_enabled = winrt::Windows::UI::Notifications::ToastNotificationManager::CreateToastNotifier(L"com.must.orbit").Setting() ==
              winrt::Windows::UI::Notifications::NotificationSetting::Enabled;
          }
          else {
            const auto history=winrt::Windows::UI::Notifications::ToastNotificationManager::History().GetHistory(L"com.must.orbit");
            for(const auto& toast:history) {
              try {delivered.emplace_back(std::stoi(winrt::to_string(toast.Tag())));} catch(...) {}
            }
          }
        } catch(const winrt::hresult_error& error) {hr=error.code();}
          catch(...) {hr=E_FAIL;}
        CoUninitialize();
        auto completion=new std::function<void()>([result=std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(std::move(result)),hr,operation,notifications_enabled,delivered=std::move(delivered)]() {
          if(FAILED(hr)) result->Error("reminder_native",std::to_string(static_cast<long>(hr)));
          else if(operation=="deliveredIds") result->Success(flutter::EncodableValue(delivered));
          else if(operation=="notificationsEnabled") result->Success(flutter::EncodableValue(notifications_enabled));
          else result->Success();
        });
        if(!PostMessageW(window,WM_APP+51,0,reinterpret_cast<LPARAM>(completion))) delete completion;
      }).detach();
    } else result->NotImplemented();
  });
  return channel;
}
void CompleteReminderOperation(LPARAM operation) {
  std::unique_ptr<std::function<void()>> completion(reinterpret_cast<std::function<void()>*>(operation));
  (*completion)();
}
bool ForwardReminderMaintenance() {
  const HWND window=FindWindowW(nullptr,L"Orbit");
  if(!window) return false;
  const char command[]="maintenance";
  COPYDATASTRUCT data{0x4F524249,sizeof(command),const_cast<char*>(command)};
  DWORD_PTR result=0;
  return SendMessageTimeoutW(window,WM_COPYDATA,0,reinterpret_cast<LPARAM>(&data),SMTO_ABORTIFHUNG,2000,&result)!=0;
}
