#include "strong_reminders.h"
#include "reminder_audio.h"
#include <sddl.h>
#include <windows.h>
#include <shlobj.h>
#include <taskschd.h>
#include <comdef.h>
#include <wrl/client.h>
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Data.Xml.Dom.h>
#include <winrt/Windows.UI.Notifications.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <fstream>
#include <filesystem>
#include <chrono>
#include <charconv>
#include <cmath>
#include <random>
#include <thread>
#include <algorithm>
#include <functional>
#include <map>
#include <mutex>
#include <string_view>
#include <climits>
#include <set>
using namespace winrt::Windows::Data::Json;
using namespace winrt::Windows::UI::Notifications;
using Microsoft::WRL::ComPtr;
namespace {
constexpr wchar_t appId[]=L"com.must.orbit";
thread_local long long testClock=-1;
std::wstring testStatePath;
bool testSchedule=false;
long long Now(){if(testClock>=0)return testClock;return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::system_clock::now().time_since_epoch()).count();}
JsonValue Num(long long n){return JsonValue::CreateNumberValue(static_cast<double>(n));}
void Put(JsonObject s,const wchar_t* k,const wchar_t* v){s.SetNamedValue(k,JsonValue::CreateStringValue(v));}
long long N(JsonObject s,const wchar_t* k,long long fallback=0){return static_cast<long long>(s.GetNamedNumber(k,static_cast<double>(fallback)));}
std::wstring StatePath() {
  if (!testStatePath.empty()) return testStatePath;
  PWSTR path = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &path))) {
    throw std::runtime_error("Application data unavailable");
  }
  std::wstring dir = std::wstring(path) + L"\\Orbit\\reminders";
  CoTaskMemFree(path);
  std::error_code error;
  std::filesystem::create_directories(dir, error);
  if (error) throw std::runtime_error("Strong reminder directory unavailable");
  return dir + L"\\strong.json";
}

void Diagnostic(JsonObject root, const wchar_t* stage, HRESULT hr, const std::wstring& key = L"");
// Callers hold the state mutex across read, mutation and replacement. Missing
// files are distinct from short reads, sharing violations and invalid JSON.
std::optional<std::string> ReadBytes(const std::wstring& path) {
  HANDLE raw = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (raw == INVALID_HANDLE_VALUE) {
    if (GetLastError() == ERROR_FILE_NOT_FOUND) return std::nullopt;
    throw std::runtime_error("Cannot open strong reminder state");
  }
  winrt::handle file(raw);
  LARGE_INTEGER size{};
  if (!GetFileSizeEx(raw, &size) || size.QuadPart < 0 || size.QuadPart > INT_MAX) {
    throw std::runtime_error("Invalid strong reminder state size");
  }
  std::string bytes(static_cast<size_t>(size.QuadPart), '\0');
  DWORD count = 0;
  if (!ReadFile(raw, bytes.data(), static_cast<DWORD>(bytes.size()), &count, nullptr) ||
      count != bytes.size()) {
    throw std::runtime_error("Incomplete strong reminder state read");
  }
  return bytes;
}

JsonObject ParseState(const std::string& bytes) {
  JsonObject root{nullptr};
  auto text = winrt::to_hstring(bytes);
  if (bytes.empty() || winrt::to_string(text) != bytes || !JsonObject::TryParse(text, root) ||
      !root.HasKey(L"pending")) return nullptr;
  for (auto key : {L"pending", L"deadlineSessions", L"deadlineEvents"}) {
    if (!root.HasKey(key)) continue;
    auto items = root.GetNamedValue(key);
    if (items.ValueType() != JsonValueType::Array) return nullptr;
    for (auto item : items.GetArray()) {
      if (item.ValueType() != JsonValueType::Object) return nullptr;
      auto entry = item.GetObject();
      const bool pending = std::wstring_view(key) == L"pending";
      auto id = entry.GetNamedValue(pending ? L"key" : L"id", JsonValue::CreateNullValue());
      if (id.ValueType() != JsonValueType::String || id.GetString().empty()) return nullptr;
      if (pending && entry.GetNamedValue(L"fireAtMillis", JsonValue::CreateNullValue()).ValueType() !=
                         JsonValueType::Number) return nullptr;
    }
  }
  if (root.HasKey(L"session") && root.GetNamedValue(L"session").ValueType() != JsonValueType::Object) {
    return nullptr;
  }
  return root;
}

// The runner disables STL exceptions. Check every I/O boundary explicitly,
// including a short write reported as successful by the underlying stream.
void ReplaceStateFile(const std::wstring& path, const std::string& bytes,
                      size_t writeLimit = SIZE_MAX) {
  auto temp = path + L".tmp";
  try {
    std::ofstream file(temp, std::ios::binary | std::ios::trunc);
    if (!file) throw std::runtime_error("Cannot create strong reminder temporary file");
    file.write(bytes.data(), static_cast<std::streamsize>(std::min(bytes.size(), writeLimit)));
    if (!file) throw std::runtime_error("Cannot write strong reminder state");
    file.flush();
    if (!file) throw std::runtime_error("Cannot flush strong reminder state");
    file.close();
    if (!file || ReadBytes(temp) != bytes) throw std::runtime_error("Incomplete strong reminder write");
    if (!MoveFileExW(temp.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
      throw std::runtime_error("Cannot replace strong reminder state");
    }
  } catch (...) {
    DeleteFileW(temp.c_str());
    throw;
  }
}

JsonObject Read() {
  const auto path = StatePath();
  const auto current = ReadBytes(path);
  if (current) {
    if (auto root = ParseState(*current)) return root;
  }
  const auto backup = ReadBytes(path + L".bak");
  if (!current && !backup) {
    JsonObject empty;
    empty.SetNamedValue(L"pending", JsonArray());
    return empty;
  }
  auto recovered = backup ? ParseState(*backup) : JsonObject{nullptr};
  if (!recovered) throw std::runtime_error("Strong reminder state is corrupt");
  if (current) {
    auto damaged = path + L".corrupt." + std::to_wstring(Now());
    if (!CopyFileW(path.c_str(), damaged.c_str(), TRUE)) {
      throw std::runtime_error("Cannot preserve corrupt strong reminder state");
    }
  }
  Diagnostic(recovered, L"stateRecovery", HRESULT_FROM_WIN32(current ? ERROR_INVALID_DATA : ERROR_FILE_NOT_FOUND));
  ReplaceStateFile(path, winrt::to_string(recovered.Stringify()));
  OutputDebugStringW(L"Orbit: strong reminder state restored from backup\n");
  return recovered;
}

void Write(JsonObject root, size_t writeLimit = SIZE_MAX) {
  const auto path = StatePath();
  const auto bytes = winrt::to_string(root.Stringify());
  const auto previous = ReadBytes(path);
  if (previous) {
    if (!ParseState(*previous)) throw std::runtime_error("Refusing to replace corrupt strong reminder state");
    ReplaceStateFile(path + L".bak", *previous);
  }
  ReplaceStateFile(path, bytes, writeLimit);
}

struct Lock {
  winrt::handle mutex;
  Lock() : mutex(CreateMutexW(nullptr, FALSE, testStatePath.empty()
                    ? L"Local\\OrbitStrongState" : L"Local\\OrbitStrongStateSelfTest")) {
    if (!mutex) throw std::runtime_error("Strong state mutex failed");
    DWORD result = WaitForSingleObject(mutex.get(), 10000);
    if (result == WAIT_TIMEOUT) {
      OutputDebugStringW(L"Orbit: strong reminder state lock timeout\n");
      throw std::runtime_error("Strong state lock timeout");
    }
    if (result != WAIT_OBJECT_0 && result != WAIT_ABANDONED) throw std::runtime_error("Strong state lock failed");
  }
  ~Lock() { ReleaseMutex(mutex.get()); }
};
bool Active(JsonObject s){auto p=s.GetNamedString(L"phase",L"");return !p.empty()&&p!=L"completed"&&p!=L"emergency"&&p!=L"unconfirmed"&&p!=L"cancelled"&&Now()<N(s,L"expiresAt");}
JsonArray Numbers(int count=6){std::vector<int> v;for(int i=1;i<=count;++i)v.push_back(i);std::mt19937 rng(std::random_device{}());std::shuffle(v.begin(),v.end(),rng);JsonArray a;for(int n:v)a.Append(Num(n));return a;}
// WinRT's typed GetNamed* defaults handle missing keys but throw on JSON
// null. ReminderAlarmSpec writes explicit nulls for optional fields.
winrt::hstring OptionalString(JsonObject obj, const wchar_t* key) {
  auto value = obj.GetNamedValue(key, JsonValue::CreateNullValue());
  return value.ValueType() == JsonValueType::String ? value.GetString() : winrt::hstring{};
}
JsonArray OptionalArray(JsonObject obj, const wchar_t* key) {
  auto value = obj.GetNamedValue(key, JsonValue::CreateNullValue());
  return value.ValueType() == JsonValueType::Array ? value.GetArray() : JsonArray();
}
// JSON numbers are doubles. Never truncate a fractional choice or wrap a bad
// index when loading a previous version's persisted challenge.
int Natural(IJsonValue value) {
  if (value.ValueType() != JsonValueType::Number) return -1;
  const double n = value.GetNumber();
  return n >= 0 && n <= INT_MAX && n == std::trunc(n) ? static_cast<int>(n) : -1;
}
int Natural(JsonObject obj, const wchar_t* key, int fallback = -1) {
  return obj.HasKey(key) ? Natural(obj.GetNamedValue(key)) : fallback;
}
std::optional<int> ParseInt(const std::string& text) {
  int value = 0;
  const auto end = text.data() + text.size();
  const auto result = std::from_chars(text.data(), end, value);
  if (result.ec != std::errc{} || result.ptr != end) return std::nullopt;
  return value;
}
long long ArithmeticAnswer(JsonObject q) {
  const long long a = Natural(q, L"a"), b = Natural(q, L"b");
  if (a < 0 || b < 0) return -1;
  auto op = OptionalString(q, L"operator");
  if (op.empty()) op = q.GetNamedBoolean(L"subtract", false) ? L"subtract" : L"add";
  if(op==L"multiply")return a*b;
  if(op==L"subtract")return a-b;
  return op==L"add" ? a+b : -1;
}
JsonArray CreateTasks(JsonObject settings) {
  std::mt19937 rng(std::random_device{}());
  auto draw=[&](int low,int high){return std::uniform_int_distribution<int>(low,high)(rng);};
  auto mode=settings.GetNamedString(L"dismissTask",L"arithmetic");
  auto rounds=std::clamp(N(settings,mode==L"mixed"?L"mixedRounds":mode==L"sequence"?L"sequenceRounds":L"arithmeticRounds",2),1LL,10LL);
  auto count=static_cast<int>(std::clamp(N(settings,L"sequenceNumberCount",6),4LL,25LL));
  JsonArray tasks;
  for(int i=0;i<rounds;++i) {
    JsonObject q;
    if(mode==L"sequence"||(mode==L"mixed"&&draw(0,1)==1)) {
      Put(q,L"type",L"sequence");q.SetNamedValue(L"numberCount",Num(count));q.SetNamedValue(L"numbers",Numbers(count));
    } else {
      Put(q,L"type",L"arithmetic");auto difficulty=settings.GetNamedString(L"arithmeticDifficulty",L"medium");
      int op=draw(0,difficulty==L"simple"?1:2);
      int a=difficulty==L"hard"&&op!=2?draw(100,999):draw(10,difficulty==L"simple"?89:99);
      int b=difficulty==L"simple"?draw(1,9):difficulty==L"hard"?(op==2?draw(10,99):draw(100,999)):op==2?draw(2,9):draw(10,99);
      if(op==1&&a<b)std::swap(a,b);
      q.SetNamedValue(L"a",Num(a));q.SetNamedValue(L"b",Num(b));q.SetNamedValue(L"subtract",JsonValue::CreateBooleanValue(op==1));
      Put(q,L"operator",op==2?L"multiply":op==1?L"subtract":L"add");
      auto answerMode=settings.GetNamedString(L"arithmeticAnswerMode",L"input");int choicesCount=answerMode==L"choice3"?3:answerMode==L"choice6"?6:0;
      std::vector<int> values;
      if(choicesCount>0) {
        int answer=static_cast<int>(ArithmeticAnswer(q));values.push_back(answer);int spread=std::max(6,answer/8);
        for(int trial=0;trial<50&&static_cast<int>(values.size())<choicesCount;++trial) {
          int candidate=answer+(draw(0,1)?1:-1)*draw(1,spread);
          if(candidate>=0&&std::find(values.begin(),values.end(),candidate)==values.end())values.push_back(candidate);
        }
        for(int delta=1;static_cast<int>(values.size())<choicesCount;++delta) {
          int candidate=answer+delta;
          if(std::find(values.begin(),values.end(),candidate)==values.end())values.push_back(candidate);
        }
        std::shuffle(values.begin(),values.end(),rng);
      }
      JsonArray choices;for(int v:values)choices.Append(Num(v));q.SetNamedValue(L"choices",choices);
    }
    tasks.Append(q);
  }
  return tasks;
}
JsonObject NewSession(JsonObject r){auto settings=r.GetNamedObject(L"strong");auto at=N(r,L"fireAtMillis");auto duration=std::clamp(N(settings,L"durationSeconds",30),5LL,300LL)*1000;JsonObject s;Put(s,L"id",r.GetNamedString(L"key").c_str());Put(s,L"phase",L"ringing");s.SetNamedValue(L"startedAt",Num(at));s.SetNamedValue(L"expiresAt",Num(at+duration*3+30000));s.SetNamedValue(L"duration",Num(duration));s.SetNamedValue(L"round",Num(1));s.SetNamedValue(L"roundEnd",Num(at+duration));s.SetNamedValue(L"nextRoundAt",Num(0));s.SetNamedValue(L"settings",settings);s.SetNamedValue(L"opened",JsonValue::CreateBooleanValue(false));s.SetNamedValue(L"progress",Num(0));s.SetNamedValue(L"openRequest",Num(0));JsonArray records;records.Append(r);s.SetNamedValue(L"records",records);
  auto tasks=CreateTasks(settings);s.SetNamedValue(L"tasks",tasks);s.SetNamedValue(L"taskIndex",Num(0));s.SetNamedValue(L"taskProgress",Num(0));
  JsonArray questions;for(auto raw:tasks){auto task=raw.GetObject();if(task.GetNamedString(L"type")==L"arithmetic")questions.Append(task);}
  s.SetNamedValue(L"questions",questions);s.SetNamedValue(L"numbers",tasks.GetObjectAt(0).GetNamedArray(L"numbers",JsonArray()));return s;
}

bool Offered(JsonArray options, int input) {
  for (auto option : options) if (Natural(option) == input) return true;
  return false;
}

void AnswerSession(JsonObject s, int input) {
  if (input < 0 || s.GetNamedString(L"phase") != L"task") return;
  const auto tasks = OptionalArray(s, L"tasks");
  const auto progress = Natural(s, L"progress", 0);
  if (progress < 0) return;

  const bool modern = tasks.Size() != 0;
  const auto settings = s.GetNamedObject(L"settings", JsonObject());
  JsonObject task;
  bool sequence;
  const int index = Natural(s, L"taskIndex", 0);
  long long legacyTotal = 0;
  if (modern) {
    if (index < 0 || static_cast<uint32_t>(index) >= tasks.Size()) return;
    auto raw = tasks.GetAt(static_cast<uint32_t>(index));
    if (raw.ValueType() != JsonValueType::Object) return;
    task = raw.GetObject();
    sequence = OptionalString(task, L"type") == L"sequence";
  } else {
    // Legacy sessions store cumulative progress and one shuffled grid.
    sequence = OptionalString(settings, L"dismissTask") == L"sequence";
    if (!sequence) {
      auto questions = OptionalArray(s, L"questions");
      legacyTotal = questions.Size();
      if (static_cast<uint32_t>(progress) >= questions.Size()) return;
      auto raw = questions.GetAt(static_cast<uint32_t>(progress));
      if (raw.ValueType() != JsonValueType::Object) return;
      task = raw.GetObject();
    }
  }

  int count = 1, step = 0;
  bool correct;
  if (sequence) {
    auto numbers = OptionalArray(modern ? task : s, L"numbers");
    const auto size = !modern && numbers.Size() == 0 ? 6u : numbers.Size();
    if (size < 4 || size > 25) return;
    count = static_cast<int>(size);
    if (!modern) {
      legacyTotal = std::clamp(N(settings, L"sequenceRounds", 2), 1LL, 10LL) * count;
      if (progress >= legacyTotal) return;
    }
    step = modern ? Natural(s, L"taskProgress", 0) : progress % count;
    if (step < 0 || step >= count || (input > 0 && input <= step)) return;
    correct = input == step + 1 && (!numbers.Size() || Offered(numbers, input));
  } else {
    auto choices = OptionalArray(task, L"choices");
    correct = ArithmeticAnswer(task) == input && (!choices.Size() || Offered(choices, input));
  }
  s.SetNamedValue(L"wrong", JsonValue::CreateBooleanValue(!correct));
  if (!correct) return;

  const long long next = progress + 1LL;
  s.SetNamedValue(L"progress", Num(next));
  if (!modern) {
    if (next == legacyTotal) Put(s, L"phase", L"completed");
    else if (sequence && next % count == 0) s.SetNamedValue(L"numbers", Numbers(count));
  } else if (step + 1 < count) {
    s.SetNamedValue(L"taskProgress", Num(step + 1));
  } else {
    const auto nextIndex = static_cast<uint32_t>(index) + 1;
    s.SetNamedValue(L"taskIndex", Num(nextIndex));
    s.SetNamedValue(L"taskProgress", Num(0));
    JsonArray numbers;
    if (nextIndex == tasks.Size()) Put(s, L"phase", L"completed");
    else if (tasks.GetAt(nextIndex).ValueType() == JsonValueType::Object) {
      numbers = OptionalArray(tasks.GetObjectAt(nextIndex), L"numbers");
    }
    s.SetNamedValue(L"numbers", numbers);
  }
}

void MarkUnconfirmed(JsonObject session) {
  Put(session, L"phase", L"unconfirmed");
  JsonObject final;
  final.SetNamedValue(L"sessionId", session.GetNamedValue(L"id"));
  Put(final, L"status", L"pending");
  session.SetNamedValue(L"finalNotification", final);
}

// Only a transition creates a pending final. Legacy terminal sessions and
// submissions interrupted between Show and its receipt must never be replayed.
bool ClaimFinalNotification(JsonObject session) {
  auto final = session.GetNamedObject(L"finalNotification", JsonObject());
  if (OptionalString(session, L"phase") != L"unconfirmed" ||
      OptionalString(final, L"status") != L"pending" ||
      OptionalString(final, L"sessionId") != OptionalString(session, L"id")) return false;
  // Allow the scheduled worker's one-minute retry, never a later day's launch.
  if (Now() > N(session, L"expiresAt") + 60000) {
    Put(final, L"status", L"expired");
    return false;
  }
  Put(final, L"status", L"submitting");
  return true;
}

void Advance(JsonObject s, bool leaving = false) {
  const auto phase = s.GetNamedString(L"phase", L"");
  if (phase == L"completed" || phase == L"emergency" || phase == L"unconfirmed" || phase == L"cancelled") return;
  const auto now = Now();
  const auto expiry = N(s, L"expiresAt");
  if (now >= expiry) {
    MarkUnconfirmed(s);
    return;
  }

  // Only the absolute session cap and active challenge deadline can interrupt
  // an attempt. Keep roundEnd unchanged and defer consuming rounds until exit.
  const bool challenge = phase == L"ready" || phase == L"task";
  if (challenge) {
    auto deadline = N(s, phase == L"ready" ? L"prepareDeadline" : L"answerDeadline");
    if (!leaving && now < deadline) return;
    Put(s, L"phase", L"timeout");
  }
  const auto end = N(s, L"roundEnd");
  const auto pending = N(s, L"nextRoundAt");
  if (now < end && pending == 0) return;
  const auto round = N(s, L"round");
  if (round >= 3) {
    MarkUnconfirmed(s);
    return;
  }
  // Timeout/leave resumes ringing immediately, including during a quiet gap.
  const auto next = pending > 0 ? pending : end + 15000;
  if (!challenge && now < next) {
    s.SetNamedValue(L"nextRoundAt", Num(next));
    return;
  }
  s.SetNamedValue(L"round", Num(round + 1));
  s.SetNamedValue(L"roundEnd", Num(std::min(now + N(s, L"duration"), expiry)));
  s.SetNamedValue(L"nextRoundAt", Num(0));
}

void OpenSession(JsonObject s) {
  if (!Active(s)) return;
  s.SetNamedValue(L"openRequest", Num(N(s, L"openRequest") + 1));
  if (!s.GetNamedBoolean(L"opened", false) && s.GetNamedString(L"phase") == L"ringing") {
    s.SetNamedValue(L"opened", JsonValue::CreateBooleanValue(true));
    Put(s, L"phase", L"ready");
    auto seconds = std::clamp(N(s.GetNamedObject(L"settings", JsonObject()), L"prepareSeconds", 15), 5LL, 60LL);
    s.SetNamedValue(L"prepareDeadline", Num(std::min(Now() + seconds * 1000, N(s, L"expiresAt"))));
  }
}

void BeginSession(JsonObject s) {
  if (!Active(s) || s.GetNamedString(L"phase") == L"task") return;
  Put(s, L"phase", L"task");
  s.SetNamedValue(L"opened", JsonValue::CreateBooleanValue(true));
  s.SetNamedValue(L"wrong", JsonValue::CreateBooleanValue(false));
  auto seconds = std::clamp(N(s.GetNamedObject(L"settings", JsonObject()), L"answerSeconds", 30), 10LL, 120LL);
  s.SetNamedValue(L"answerDeadline", Num(std::min(Now() + seconds * 1000, N(s, L"expiresAt"))));
}

// Called under the state mutex. A late answer or hold must never affect the
// next reminder. The returned flag limits cleanup to the completing action.
bool ApplyChallengeCommand(JsonObject s, const std::string& command, const std::string& argument,
                           const std::optional<std::string>& session_id = std::nullopt) {
  const bool current = !session_id || *session_id == winrt::to_string(s.GetNamedString(L"id", L""));
  Advance(s, current && command == "strongLeave");
  if (!current || !Active(s)) return false;
  if (command == "strongOpen") OpenSession(s);
  if (command == "strongBegin") BeginSession(s);
  if (command == "strongEmergency") {
    Put(s, L"phase", L"emergency");
    return true;
  }
  if (command == "strongAnswer") {
    auto answer = ParseInt(argument);
    if (answer) AnswerSession(s, *answer);
    return s.GetNamedString(L"phase") == L"completed";
  }
  return false;
}
bool DeadlineRecord(JsonObject r){return OptionalString(r,L"acknowledgementMode")==L"openApp";}
std::wstring DeadlineIdentity(JsonObject r){return std::wstring(r.GetNamedString(L"deadlineId").c_str())+L":"+std::to_wstring(N(r,L"leadMinutes"))+L":"+std::to_wstring(N(r,L"fireAtMillis"));}
JsonObject NewDeadlineSession(JsonObject r){auto s=NewSession(r);s.Remove(L"questions");s.Remove(L"numbers");s.Remove(L"tasks");s.Remove(L"taskIndex");s.Remove(L"taskProgress");return s;}
void AdvanceDeadline(JsonObject s){
  auto phase=s.GetNamedString(L"phase",L"");if(phase==L"completed"||phase==L"cancelled"||phase==L"unconfirmed")return;
  if (Now() >= N(s, L"expiresAt")) { MarkUnconfirmed(s); return; }
  auto duration=N(s,L"duration");auto round=std::clamp((Now()-N(s,L"startedAt"))/(duration+15000)+1,1LL,3LL);
  s.SetNamedValue(L"round",Num(round));s.SetNamedValue(L"roundEnd",Num(N(s,L"startedAt")+(round-1)*(duration+15000)+duration));
}
bool NeedsToast(JsonObject s) {
  auto phase = s.GetNamedString(L"phase", L"");
  return Active(s) && phase != L"ready" && phase != L"task";
}
bool Ringing(JsonObject s){return NeedsToast(s)&&Now()<N(s,L"roundEnd");}

// Closed epoch-millisecond intervals. The Dart plan includes the five-minute
// hand-in buffer. Re-read them under the state lock on every worker iteration.
bool ExamOverlap(JsonObject root, long long start, long long end) {
  for (auto raw : root.GetNamedArray(L"examWindows", JsonArray())) {
    auto window = raw.GetObject();
    if (start <= N(window, L"endAtMillis") && end >= N(window, L"startAtMillis")) return true;
  }
  return false;
}

bool ExamBlocks(JsonObject root, JsonObject record) {
  if (OptionalString(record, L"payload") == L"test_strong_reminder") return false;
  const auto at = N(record, L"fireAtMillis");
  const auto seconds = std::clamp(N(record.GetNamedObject(L"strong"), L"durationSeconds", 30), 5LL, 300LL);
  const auto length = seconds * 3000 + 30000;
  return ExamOverlap(root, at, at + length) || ExamOverlap(root, Now(), Now() + length);
}

void QuietActive(JsonObject root, JsonObject session, std::vector<JsonObject>& ordinary) {
  if (!Active(session) ||
      !ExamOverlap(root, (std::min)(Now(), N(session, L"startedAt", Now())), N(session, L"expiresAt"))) return;
  JsonArray tests;
  for (auto raw : session.GetNamedArray(L"records")) {
    auto record = raw.GetObject();
    if (OptionalString(record, L"payload") == L"test_strong_reminder") tests.Append(record);
    // Attendance already has a separate, silent, actionable toast.
    else if (!session.GetNamedBoolean(L"attendance", false)) ordinary.push_back(record);
  }
  if (tests.Size()) session.SetNamedValue(L"records", tests);
  else Put(session, L"phase", L"cancelled");
}

void MergeRecord(JsonObject session, JsonObject record) {
  auto records = OptionalArray(session, L"records");
  for (auto raw : records) {
    if (raw.ValueType() == JsonValueType::Object &&
        raw.GetObject().GetNamedString(L"key", L"") == record.GetNamedString(L"key")) return;
  }
  records.Append(record);
  session.SetNamedValue(L"records", records);
}

JsonArray UnacknowledgedJobs(JsonArray jobs, JsonObject session) {
  // One challenge can represent several different repeating occurrences.
  std::set<std::pair<winrt::hstring, winrt::hstring>> confirmed;
  for (auto raw : OptionalArray(session, L"records")) {
    if (raw.ValueType() != JsonValueType::Object) continue;
    auto record = raw.GetObject();
    auto rule = OptionalString(record, L"ruleId");
    auto occurrence = OptionalString(record, L"sessionId");
    if (!rule.empty() && !occurrence.empty()) confirmed.emplace(rule, occurrence);
  }
  JsonArray retained;
  for (auto value : jobs) {
    auto job = value.GetObject();
    if (!confirmed.count({OptionalString(job, L"ruleId"), OptionalString(job, L"sessionId")})) {
      retained.Append(job);
    }
  }
  return retained;
}
bool OrbitVisible(JsonObject root,bool focused){
  auto window=reinterpret_cast<HWND>(static_cast<intptr_t>(N(root,L"appWindow")));DWORD pid=0;
  if(!window||!IsWindow(window)||!IsWindowVisible(window)||IsIconic(window))return false;
  GetWindowThreadProcessId(window,&pid);return pid==static_cast<DWORD>(N(root,L"appPid"))&&(!focused||GetForegroundWindow()==window);
}
void HideRecord(JsonObject record){try{ToastNotificationManager::History().Remove(winrt::to_hstring(std::to_string(N(record,L"notificationId"))),L"orbit_strong",appId);}catch(...) {}}
void HideRecords(JsonObject session){for(auto record:session.GetNamedArray(L"records",JsonArray()))HideRecord(record.GetObject());}
void ConfirmDeadlines(JsonObject root, std::vector<JsonObject>* hide = nullptr) {
  auto events=root.GetNamedArray(L"deadlineEvents",JsonArray());
  for(auto raw:root.GetNamedArray(L"deadlineSessions",JsonArray())){
    auto s=raw.GetObject();AdvanceDeadline(s);if(!Active(s))continue;
    Put(s,L"phase",L"completed");auto r=s.GetNamedArray(L"records").GetObjectAt(0);if(hide)hide->push_back(r);
    JsonObject event;event.SetNamedValue(L"id",s.GetNamedValue(L"id"));event.SetNamedValue(L"deadlineId",r.GetNamedValue(L"deadlineId"));
    event.SetNamedValue(L"leadMinutes",r.GetNamedValue(L"leadMinutes"));event.SetNamedValue(L"fireAtMillis",r.GetNamedValue(L"fireAtMillis"));events.Append(event);
  }
  root.SetNamedValue(L"deadlineEvents",events);
}
JsonObject DeadlineEvents(JsonObject root){JsonObject output;output.SetNamedValue(L"events",root.GetNamedArray(L"deadlineEvents",JsonArray()));return output;}
JsonArray DeadlineSessions(JsonObject root){JsonArray kept;for(auto raw:root.GetNamedArray(L"deadlineSessions",JsonArray())){auto s=raw.GetObject();AdvanceDeadline(s);if(Now()<N(s,L"expiresAt")+7*86400000LL)kept.Append(s);}root.SetNamedValue(L"deadlineSessions",kept);return kept;}

void Diagnostic(JsonObject root, const wchar_t* stage, HRESULT hr, const std::wstring& key) {
  auto data=root.GetNamedObject(L"diagnostics",JsonObject());auto instances=data.GetNamedObject(L"instances",JsonObject());auto instance=key.empty()?JsonObject():instances.GetNamedObject(key,JsonObject());auto old=key.empty()?data.GetNamedObject(stage,JsonObject()):instance.GetNamedObject(stage,JsonObject());
  if(old.HasKey(L"hr")&&N(old,L"hr")==hr&&old.GetNamedString(L"key",L"")==key)return;
  JsonObject entry;entry.SetNamedValue(L"hr",Num(hr));entry.SetNamedValue(L"ok",JsonValue::CreateBooleanValue(SUCCEEDED(hr)));entry.SetNamedValue(L"at",Num(Now()));Put(entry,L"key",key.c_str());data.SetNamedValue(stage,entry);
  if(!key.empty()){instance.SetNamedValue(stage,entry);instance.SetNamedValue(L"at",Num(Now()));instances.SetNamedValue(key,instance);
    while(instances.Size()>64){winrt::hstring oldest;long long at=LLONG_MAX;for(auto item:instances){auto time=N(item.Value().GetObject(),L"at");if(time<at){at=time;oldest=item.Key();}}instances.Remove(oldest);}
    data.SetNamedValue(L"instances",instances);
  }
  auto previous=data.GetNamedArray(L"events",JsonArray());JsonArray events;for(uint32_t i=previous.Size()>19?previous.Size()-19:0;i<previous.Size();++i)events.Append(previous.GetAt(i));
  auto event=JsonObject::Parse(entry.Stringify());Put(event,L"stage",stage);events.Append(event);data.SetNamedValue(L"events",events);root.SetNamedValue(L"diagnostics",data);
}
void Report(const wchar_t* stage,HRESULT hr,const std::wstring& key=L""){try{Lock lock;auto root=Read();auto before=root.Stringify();Diagnostic(root,stage,hr,key);if(root.Stringify()!=before)Write(root);}catch(...) {}}
HRESULT EnsureNotificationRegistration(){
  try{auto exe=ExecutablePath();HKEY key=nullptr;auto set=[&](const std::wstring& path,const wchar_t* name,const std::wstring& value){auto result=RegCreateKeyExW(HKEY_CURRENT_USER,path.c_str(),0,nullptr,0,KEY_WRITE,nullptr,&key,nullptr);if(result!=ERROR_SUCCESS)throw winrt::hresult_error(HRESULT_FROM_WIN32(result));result=RegSetValueExW(key,name,0,REG_SZ,reinterpret_cast<const BYTE*>(value.c_str()),static_cast<DWORD>((value.size()+1)*sizeof(wchar_t)));RegCloseKey(key);key=nullptr;if(result!=ERROR_SUCCESS)throw winrt::hresult_error(HRESULT_FROM_WIN32(result));};
    const std::wstring app=L"Software\\Classes\\AppUserModelId\\com.must.orbit";
    set(app,L"DisplayName",L"Orbit");set(app,L"CustomActivator",L"{7f8d9c2a-4b1e-4f6a-9c3d-2e1f0a9b8c7d}");
    set(L"Software\\Classes\\CLSID\\{7f8d9c2a-4b1e-4f6a-9c3d-2e1f0a9b8c7d}\\LocalServer32",nullptr,L"\""+exe+L"\" --notification-action");return S_OK;
  }catch(const winrt::hresult_error& error){return error.code();}catch(...){return E_FAIL;}
}
HRESULT ScheduleWorker(long long at){
  if(!testStatePath.empty()&&!testSchedule)return S_OK;
  auto exe=ExecutablePath();wchar_t user[256];DWORD size=256;if(!GetUserNameW(user,&size))return E_FAIL;
  ComPtr<ITaskService> service;HRESULT hr=CoCreateInstance(CLSID_TaskScheduler,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&service));if(FAILED(hr))return hr;hr=service->Connect(_variant_t(),_variant_t(),_variant_t(),_variant_t());if(FAILED(hr))return hr;ComPtr<ITaskFolder> folder;hr=service->GetFolder(_bstr_t(L"\\"),&folder);if(FAILED(hr))return hr;
  std::wstring name=(testStatePath.empty()?L"Orbit Strong Reminder ":L"Orbit Strong Reminder Self Test ")+std::wstring(user);
  if (at == 0) {
    hr = folder->DeleteTask(_bstr_t(name.c_str()), 0);
    return hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ? S_OK : hr;
  }
  ComPtr<ITaskDefinition> task;hr=service->NewTask(0,&task);if(FAILED(hr))return hr;ComPtr<ITaskSettings> settings;hr=task->get_Settings(&settings);if(FAILED(hr))return hr;settings->put_Enabled(VARIANT_TRUE);settings->put_StartWhenAvailable(VARIANT_TRUE);settings->put_DisallowStartIfOnBatteries(VARIANT_FALSE);settings->put_StopIfGoingOnBatteries(VARIANT_FALSE);settings->put_ExecutionTimeLimit(_bstr_t(L"PT1H"));settings->put_MultipleInstances(TASK_INSTANCES_IGNORE_NEW);
  HANDLE token=nullptr;if(!OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY,&token))return HRESULT_FROM_WIN32(GetLastError());DWORD needed=0;GetTokenInformation(token,TokenUser,nullptr,0,&needed);std::vector<BYTE> tokenData(needed);if(!GetTokenInformation(token,TokenUser,tokenData.data(),needed,&needed)){auto error=GetLastError();CloseHandle(token);return HRESULT_FROM_WIN32(error);}CloseHandle(token);LPWSTR sid=nullptr;if(!ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER*>(tokenData.data())->User.Sid,&sid))return HRESULT_FROM_WIN32(GetLastError());std::wstring userId(sid);LocalFree(sid);
  settings->put_RestartInterval(_bstr_t(L"PT1M"));settings->put_RestartCount(1);
  ComPtr<IPrincipal> principal;hr=task->get_Principal(&principal);if(FAILED(hr))return hr;principal->put_UserId(_bstr_t(userId.c_str()));principal->put_LogonType(TASK_LOGON_INTERACTIVE_TOKEN);principal->put_RunLevel(TASK_RUNLEVEL_LUA);
  ComPtr<ITriggerCollection> triggers;hr=task->get_Triggers(&triggers);if(FAILED(hr))return hr;ComPtr<ITrigger> trigger;hr=triggers->Create(TASK_TRIGGER_TIME,&trigger);if(FAILED(hr))return hr;ComPtr<ITimeTrigger> timer;hr=trigger.As(&timer);if(FAILED(hr))return hr;
  FILETIME ft;ULARGE_INTEGER u;u.QuadPart=static_cast<ULONGLONG>(std::max(at,Now()+1000))*10000ULL+116444736000000000ULL;ft.dwLowDateTime=u.LowPart;ft.dwHighDateTime=u.HighPart;SYSTEMTIME time;FileTimeToSystemTime(&ft,&time);wchar_t boundary[40];swprintf_s(boundary,L"%04u-%02u-%02uT%02u:%02u:%02uZ",time.wYear,time.wMonth,time.wDay,time.wHour,time.wMinute,time.wSecond);timer->put_StartBoundary(_bstr_t(boundary));
  ComPtr<IActionCollection> actions;hr=task->get_Actions(&actions);if(FAILED(hr))return hr;ComPtr<IAction> action;hr=actions->Create(TASK_ACTION_EXEC,&action);if(FAILED(hr))return hr;ComPtr<IExecAction> exec;hr=action.As(&exec);if(FAILED(hr))return hr;
  if (FAILED(hr = exec->put_Path(_bstr_t(exe.c_str())))) return hr;
  std::wstring workerArgs = testStatePath.empty() ? L"--strong-worker" : L"--strong-worker-test \"" + testStatePath + L"\"";
  if (FAILED(hr = exec->put_Arguments(_bstr_t(workerArgs.c_str())))) return hr;
  const auto directory = exe.substr(0, exe.find_last_of(L"\\"));
  if (FAILED(hr = exec->put_WorkingDirectory(_bstr_t(directory.c_str())))) return hr;
  ComPtr<IRegisteredTask> registered;
  return folder->RegisterTaskDefinition(_bstr_t(name.c_str()),task.Get(),TASK_CREATE_OR_UPDATE,_variant_t(userId.c_str()),_variant_t(),TASK_LOGON_INTERACTIVE_TOKEN,_variant_t(L""),&registered);
}
void RecordWorkerStart(const PROCESS_INFORMATION& info) {
  const DWORD pid = info.dwProcessId;
  CloseHandle(info.hThread);
  CloseHandle(info.hProcess);
  Lock lock;
  auto root = Read();
  auto diagnostics = root.GetNamedObject(L"diagnostics", JsonObject());
  diagnostics.SetNamedValue(L"workerPid", Num(pid));
  root.SetNamedValue(L"diagnostics", diagnostics);
  Diagnostic(root, L"workerStart", S_OK);
  Write(root);
}

HRESULT CreateWorker(PROCESS_INFORMATION& info) {
  const auto exe = ExecutablePath();
  auto command = L"\"" + exe + L"\" --strong-worker";
  if (!testStatePath.empty()) command += L"-test \"" + testStatePath + L"\"";
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  if (!CreateProcessW(exe.c_str(), command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW,
                      nullptr, nullptr, &startup, &info)) return HRESULT_FROM_WIN32(GetLastError());
  return S_OK;
}

HRESULT StartWorker() {
  PROCESS_INFORMATION info{};
  auto hr = CreateWorker(info);
  if (FAILED(hr)) return hr;
  RecordWorkerStart(info);
  return S_OK;
}
long long Earliest(JsonArray jobs){long long at=0;for(auto j:jobs){auto n=N(j.GetObject(),L"fireAtMillis");if(at==0||n<at)at=n;}return at;}

// Each change of the desired trigger is committed with its generation. An RPC
// that finishes out of order must restore the newest trigger before returning.
void RequestTask(JsonObject root) {
  root.SetNamedValue(L"taskGeneration", Num(N(root, L"taskGeneration") + 1));
}

void RefreshWorkerTask(const std::function<HRESULT(long long)>& schedule = ScheduleWorker) {
  for (;;) {
    long long generation, at;
    {
      Lock lock;
      auto root = Read();
      generation = N(root, L"taskGeneration");
      at = Earliest(root.GetNamedArray(L"pending"));
    }
    const auto hr = schedule(at);
    Lock lock;
    auto root = Read();
    if (generation != N(root, L"taskGeneration") || at != Earliest(root.GetNamedArray(L"pending"))) continue;
    Diagnostic(root, L"task", hr);
    if (SUCCEEDED(hr)) root.SetNamedValue(L"taskRegisteredGeneration", Num(generation));
    Write(root);
    if (FAILED(hr)) throw std::runtime_error("Windows reminder task registration failed: " + std::to_string(hr));
    return;
  }
}

bool SimulateFinalToasts() {
  return testStatePath.find(L".final-self-test.json") != std::wstring::npos;
}

void ShowOrdinary(JsonObject record, ToastNotifier& notifier) {
  winrt::Windows::Data::Xml::Dom::XmlDocument doc;
  auto xml = OptionalString(record, L"normalXml");
  if (xml.empty()) {
    // Older jobs contain only alarm XML. Rebuild without the alarm scenario,
    // looping audio or challenge activation. DOM setters escape user text.
    doc.LoadXml(LR"(<toast><visual><binding template="ToastGeneric"><text/><text/></binding></visual></toast>)");
    doc.DocumentElement().SetAttribute(L"launch", OptionalString(record, L"payload"));
    auto texts = doc.GetElementsByTagName(L"text");
    texts.Item(0).InnerText(OptionalString(record, L"title"));
    texts.Item(1).InnerText(OptionalString(record, L"body"));
  } else {
    doc.LoadXml(xml);
  }
  if (SimulateFinalToasts()) {
    Lock lock;
    auto root = Read();
    root.SetNamedValue(L"testOrdinaryCount", Num(N(root, L"testOrdinaryCount") + 1));
    Write(root);
    return;
  }
  if (!notifier) notifier = ToastNotificationManager::CreateToastNotifier(appId);
  ToastNotification toast(doc);
  toast.Tag(winrt::to_hstring(std::to_string(N(record, L"notificationId"))));
  notifier.Show(toast);
}

void ShowFinalNotification(JsonObject record, ToastNotifier& notifier) {
  if (SimulateFinalToasts()) {
    Lock lock;
    auto root = Read();
    root.SetNamedValue(L"testFinalCount", Num(N(root, L"testFinalCount") + 1));
    Write(root);
    return;
  }
  if (!notifier) notifier = ToastNotificationManager::CreateToastNotifier(appId);
  if (notifier.Setting() != NotificationSetting::Enabled) throw winrt::hresult_error(E_ACCESSDENIED);
  auto xml = winrt::to_string(record.GetNamedString(L"xml"));
  auto from = xml.find("<audio ");
  auto end = xml.find("/>", from);
  if (from != std::string::npos && end != std::string::npos) {
    xml.replace(from, end + 2 - from, "<audio silent=\"true\"/>");
  }
  auto guide = xml.find("</binding>");
  if (guide != std::string::npos) xml.insert(guide, "<text>未确认 / Not confirmed</text>");
  winrt::Windows::Data::Xml::Dom::XmlDocument doc;
  doc.LoadXml(winrt::to_hstring(xml));
  ToastNotification toast(doc);
  toast.Tag(winrt::to_hstring(std::to_string(N(record, L"notificationId"))));
  toast.Group(L"orbit_strong");
  notifier.Show(toast);
}

void SubmitFinalNotification(JsonObject session, ToastNotifier& notifier) {
  bool submitted = true;
  for (auto raw : session.GetNamedArray(L"records")) {
    // Retry only a record whose submission explicitly failed, once.
    for (int attempt = 0; attempt < 2; ++attempt) {
      try {
        ShowFinalNotification(raw.GetObject(), notifier);
        break;
      } catch (...) {
        if (attempt == 1) submitted = false;
      }
    }
  }
  Lock lock;
  auto root = Read();
  auto id = session.GetNamedString(L"id");
  auto update = [&](JsonObject current) {
    auto final = current.GetNamedObject(L"finalNotification", JsonObject());
    if (OptionalString(current, L"id") != id || OptionalString(final, L"sessionId") != id ||
        OptionalString(final, L"status") != L"submitting") return;
    Put(final, L"status", submitted ? L"submitted" : L"failed");
  };
  update(root.GetNamedObject(L"session", JsonObject()));
  for (auto raw : OptionalArray(root, L"deadlineSessions")) update(raw.GetObject());
  Diagnostic(root, L"finalNotification", submitted ? S_OK : E_FAIL, id.c_str());
  Write(root);
}

void PrepareOpen(JsonObject root, JsonObject session) {
  if (session.GetNamedString(L"phase", L"") != L"timeout") return;
  auto reposts = root.GetNamedArray(L"reposts", JsonArray());
  for (auto raw : session.GetNamedArray(L"records", JsonArray())) {
    reposts.Append(raw.GetObject().GetNamedValue(L"notificationId"));
  }
  root.SetNamedValue(L"reposts", reposts);
}
}
// One immediate toast, with optional audio in the existing native worker.
// Keep it out of the course challenge and the deadline receipt queue.
static JsonObject NewAttendanceSession(JsonObject record) {
  JsonObject session, identity;
  JsonArray records;
  auto settings = record.GetNamedObject(L"strong");
  auto duration = std::clamp(N(settings, L"durationSeconds", 30), 5LL, 300LL) * 1000;
  auto end = (std::min)(N(record, L"until"), N(record, L"fireAtMillis") + duration);
  identity.SetNamedValue(L"key", record.GetNamedValue(L"key"));
  records.Append(identity);
  session.SetNamedValue(L"records", records);
  session.SetNamedValue(L"id", record.GetNamedValue(L"key"));
  session.SetNamedValue(L"settings", settings);
  session.SetNamedValue(L"attendance", JsonValue::CreateBooleanValue(true));
  session.SetNamedValue(L"startedAt", record.GetNamedValue(L"fireAtMillis"));
  session.SetNamedValue(L"expiresAt", Num(end));
  session.SetNamedValue(L"roundEnd", Num(end));
  session.SetNamedValue(L"round", Num(1));
  Put(session, L"phase", L"ringing");
  return session;
}

static void AttendanceCommand(const std::string& argument) {
  constexpr wchar_t tag[] = L"attendance";
  constexpr wchar_t group[] = L"orbit_attendance";
  if (argument.empty()) {
    {
      Lock lock;
      auto root = Read();
      if (root.HasKey(L"attendanceSession")) {
        root.Remove(L"attendanceSession");
        Write(root);
      }
    }
    ToastNotificationManager::History().Remove(tag, group, appId);
    return;
  }
  auto record = JsonObject::Parse(winrt::to_hstring(argument));
  const auto until = N(record, L"until");
  if (until <= Now()) return;
  winrt::check_hresult(EnsureNotificationRegistration());
  auto notifier = ToastNotificationManager::CreateToastNotifier(appId);
  if (notifier.Setting() != NotificationSetting::Enabled) throw winrt::hresult_error(E_ACCESSDENIED);
  bool strong = record.GetNamedObject(L"strong").GetNamedBoolean(L"enabled");
  if (strong) {
    auto session = NewAttendanceSession(record);
    {
      Lock lock;
      auto root = Read();
      strong = !ExamBlocks(root, record);
      if (strong) {
        root.SetNamedValue(L"attendanceSession", session);
        Write(root);
      }
    }
    if (strong && FAILED(StartWorker())) {
      Lock lock;
      auto root = Read();
      if (root.HasKey(L"attendanceSession")) root.Remove(L"attendanceSession");
      Write(root);
      strong = false;
    }
  }
  winrt::Windows::Data::Xml::Dom::XmlDocument document;
  document.LoadXml(record.GetNamedString(strong ? L"silentXml" : L"xml"));
  ToastNotification toast(document);
  toast.Tag(tag);
  toast.Group(group);
  toast.Priority(ToastNotificationPriority::High);
  toast.ExpirationTime(winrt::clock::now() + std::chrono::milliseconds(until - Now()));
  try {
    notifier.Show(toast);
  } catch (...) {
    if (strong) {
      Lock lock;
      auto root = Read();
      if (root.HasKey(L"attendanceSession")) root.Remove(L"attendanceSession");
      Write(root);
    }
    throw;
  }
}

std::string StrongCommand(const std::string& command, const std::string& argument,
                          const std::optional<std::string>& session_id) {
  if (command == "strongExamWindows") {
    auto windows = JsonArray::Parse(winrt::to_hstring(argument));
    for (auto raw : windows) {
      auto window = raw.GetObject();
      if (window.GetNamedNumber(L"startAtMillis") > window.GetNamedNumber(L"endAtMillis"))
        throw std::runtime_error("Invalid exam window");
    }
    Lock lock;
    auto root = Read();
    root.SetNamedValue(L"examWindows", windows);
    Write(root);
    return {};
  }
  if (command == "strongAttendanceShow" || command == "strongAttendanceCancel") {
    AttendanceCommand(command == "strongAttendanceShow" ? argument : std::string());
    return {};
  }
  bool start = false, finished = false, refresh = false;
  std::vector<JsonObject> hide;
  std::string output;
  {Lock lock;auto root=Read();auto before=root.Stringify();auto s=root.GetNamedObject(L"session",JsonObject());
  if (s.HasKey(L"phase")) finished = ApplyChallengeCommand(s, command, argument, session_id);
  auto pending=root.GetNamedArray(L"pending",JsonArray());auto deadlines=DeadlineSessions(root);
  if(command=="strongDiagnostics") {auto diagnostics=root.GetNamedObject(L"diagnostics",JsonObject());diagnostics.SetNamedValue(L"pendingCount",Num(pending.Size()));bool alive=false;auto pid=static_cast<DWORD>(N(diagnostics,L"workerPid"));if(pid){auto process=OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,FALSE,pid);if(process){DWORD exitCode=0;alive=GetExitCodeProcess(process,&exitCode)&&exitCode==STILL_ACTIVE;CloseHandle(process);}}diagnostics.SetNamedValue(L"workerAlive",JsonValue::CreateBooleanValue(alive));return winrt::to_string(diagnostics.Stringify());}
  if(command=="scheduleStrong"||command=="scheduleStrongBatch"){
    JsonArray incoming;
    if(command=="scheduleStrongBatch")incoming=JsonArray::Parse(winrt::to_hstring(argument));else incoming.Append(JsonObject::Parse(winrt::to_hstring(argument)));
    std::set<std::wstring> keys;for(auto v:pending)keys.insert(v.GetObject().GetNamedString(L"key").c_str());
    if(s.HasKey(L"records"))for(auto v:s.GetNamedArray(L"records"))keys.insert(v.GetObject().GetNamedString(L"key").c_str());
    for(auto raw:deadlines) for(auto v:raw.GetObject().GetNamedArray(L"records")) keys.insert(v.GetObject().GetNamedString(L"key").c_str());
    auto previous=Earliest(pending);
    for(auto v:incoming){auto r=v.GetObject();auto key=std::wstring(r.GetNamedString(L"key").c_str());if(keys.insert(key).second){pending.Append(r);if(N(r,L"fireAtMillis")<=Now()+1000)start=true;}}
    root.SetNamedValue(L"pending", pending);
    refresh = previous != Earliest(pending) ||
        N(root, L"taskGeneration") != N(root, L"taskRegisteredGeneration") ||
        !root.GetNamedObject(L"diagnostics", JsonObject()).GetNamedObject(L"task", JsonObject()).GetNamedBoolean(L"ok", false);
  }else if(command=="strongPendingIds") {JsonArray ids;for(auto r:pending)ids.Append(Num(N(r.GetObject(),L"notificationId")));return winrt::to_string(ids.Stringify());}
  else if(command=="strongCancel") {
    auto id = ParseInt(argument);
    if (!id) return {};
    JsonArray retained;
    for(auto r:pending)if(N(r.GetObject(),L"notificationId")!=*id)retained.Append(r);
    refresh = Earliest(pending) != Earliest(retained);
    root.SetNamedValue(L"pending",retained);
  }else if(command=="cancelStrongScheduled"){root.SetNamedValue(L"pending",JsonArray());refresh=true;}
  else if(command=="deadlineStrongOpen") {if(OrbitVisible(root,true))ConfirmDeadlines(root, &hide);output=winrt::to_string(DeadlineEvents(root).Stringify());}
  else if(command=="deadlineStrongEventsHandled") {
    auto ids=JsonArray::Parse(winrt::to_hstring(argument));std::set<std::wstring> handled;for(auto id:ids)handled.insert(id.GetString().c_str());
    JsonArray retained;for(auto raw:root.GetNamedArray(L"deadlineEvents",JsonArray()))if(!handled.count(raw.GetObject().GetNamedString(L"id").c_str()))retained.Append(raw);
    root.SetNamedValue(L"deadlineEvents",retained);output=winrt::to_string(DeadlineEvents(root).Stringify());
  }
  else if(command=="deadlineStrongReconcile") {
    auto ids=JsonArray::Parse(winrt::to_hstring(argument));std::set<std::wstring> valid;for(auto id:ids)valid.insert(id.GetString().c_str());
    for(auto raw:deadlines){auto value=raw.GetObject();if(Active(value)&&!valid.count(DeadlineIdentity(value.GetNamedArray(L"records").GetObjectAt(0)))){Put(value,L"phase",L"cancelled");for (auto record : value.GetNamedArray(L"records")) hide.push_back(record.GetObject());}}
  }
  else if(command=="stopStrongTests"){
    JsonArray retained;for(auto r:pending)if(r.GetObject().GetNamedString(L"payload")!=L"test_strong_reminder")retained.Append(r);root.SetNamedValue(L"pending",retained);refresh=true;
    if(Active(s)){JsonArray formal;for(auto r:s.GetNamedArray(L"records"))if(r.GetObject().GetNamedString(L"payload")!=L"test_strong_reminder")formal.Append(r);s.SetNamedValue(L"records",formal);if(formal.Size()==0)Put(s,L"phase",L"emergency");}
  }
  if (command == "strongOpen") PrepareOpen(root, s);
  if (finished) {
    auto retained = UnacknowledgedJobs(pending, s);
    refresh = Earliest(pending) != Earliest(retained);
    root.SetNamedValue(L"pending", retained);
  }
  if (refresh) RequestTask(root);
  if(s.HasKey(L"phase")){root.SetNamedValue(L"session",s);if(command.rfind("deadline",0)!=0)output=winrt::to_string(s.Stringify());}if(before!=root.Stringify())Write(root);}
  for (auto record : hide) HideRecord(record);
  if (finished || (command == "strongOpen" && !output.empty())) {
    auto state = JsonObject::Parse(winrt::to_hstring(output));
    if (finished || Active(state)) HideRecords(state);
  }
  if (refresh) RefreshWorkerTask();
  if(start){auto hr=StartWorker();if(FAILED(hr)){Report(L"workerStart",hr);throw std::runtime_error("Windows reminder worker could not start: "+std::to_string(hr));}}return output;
}
namespace {
// Take the latest request only after acquiring the file mutex. The UI never
// holds this queue's mutex across I/O or a wait for another process.
struct WindowQueue {
  std::mutex mutex;
  HWND pending = nullptr;
  bool activate = false;
  bool running = false;
} windows;

void ApplyWindowRequest(std::vector<JsonObject>& hide) {
  Lock lock;
  auto root = Read();
  HWND window;
  bool activate;
  {
    std::lock_guard<std::mutex> guard(windows.mutex);
    window = windows.pending;
    activate = windows.activate;
    windows.pending = nullptr;
    windows.activate = false;
  }
  DWORD pid = 0;
  if (!window || !IsWindow(window) || !GetWindowThreadProcessId(window, &pid) ||
      pid != GetCurrentProcessId()) return;
  auto before = root.Stringify();
  root.SetNamedValue(L"appWindow", Num(reinterpret_cast<intptr_t>(window)));
  root.SetNamedValue(L"appPid", Num(pid));
  if (activate && OrbitVisible(root, true)) {
    if (root.HasKey(L"attendanceSession")) root.Remove(L"attendanceSession");
    ConfirmDeadlines(root, &hide);
    auto session = root.GetNamedObject(L"session", JsonObject());
    if (session.HasKey(L"phase")) {
      ApplyChallengeCommand(session, "strongOpen", "");
      PrepareOpen(root, session);
      if (Active(session)) {
        for (auto record : session.GetNamedArray(L"records")) hide.push_back(record.GetObject());
      }
    }
  }
  if (before != root.Stringify()) Write(root);
}

DWORD WINAPI ProcessWindowRequests(void*) {
  const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  for (;;) {
    try {
      winrt::check_hresult(com);
      std::vector<JsonObject> hide;
      ApplyWindowRequest(hide);
      for (auto record : hide) HideRecord(record);
    } catch (...) {
      OutputDebugStringW(L"Orbit: failed to process strong reminder activation\n");
      std::lock_guard<std::mutex> guard(windows.mutex);
      windows.pending = nullptr;
      windows.activate = false;
    }
    std::lock_guard<std::mutex> guard(windows.mutex);
    if (!windows.pending) {
      windows.running = false;
      break;
    }
  }
  if (SUCCEEDED(com)) CoUninitialize();
  return 0;
}
}

void QueueStrongReminderWindow(void* window, bool activate) {
  std::lock_guard<std::mutex> guard(windows.mutex);
  windows.activate = activate || (windows.pending == window && windows.activate);
  windows.pending = static_cast<HWND>(window);
  if (!windows.running) {
    windows.running = QueueUserWorkItem(ProcessWindowRequests, nullptr, WT_EXECUTEDEFAULT) != FALSE;
    if (!windows.running) OutputDebugStringW(L"Orbit: cannot queue strong reminder activation\n");
  }
}
void OpenStrongReminder(){try{StrongCommand("deadlineStrongOpen");StrongCommand("strongOpen");}catch(...) {}}
int RunStrongReminderWorker(){
  auto com=CoInitializeEx(nullptr,COINIT_MULTITHREADED);if(FAILED(com))return 1;
  HANDLE worker=CreateMutexW(nullptr,FALSE,testStatePath.empty()?L"Local\\OrbitStrongWorker":L"Local\\OrbitStrongWorkerSelfTest");if(!worker){CoUninitialize();return 1;}
  auto acquired=WaitForSingleObject(worker,0);if(acquired!=WAIT_OBJECT_0&&acquired!=WAIT_ABANDONED){CloseHandle(worker);CoUninitialize();return 0;}
  int exitCode=0;
  {ReminderAudioPlayer player;
  std::map<int,ToastNotification> shown;std::map<int,long long> retries;
  std::wstring previousSound;bool fallback=false,waveFallback=false,reportedPlaying=false;ToastNotifier notifier{nullptr};
  if (!SimulateFinalToasts()) {
    auto registration=EnsureNotificationRegistration();Report(L"registration",registration);
    try{notifier=ToastNotificationManager::CreateToastNotifier(appId);Report(L"notifications",notifier.Setting()==NotificationSetting::Enabled?S_OK:E_ACCESSDENIED);}catch(const winrt::hresult_error& error){Report(L"notifications",error.code());}
  }
  try{
    for(;;){std::vector<JsonObject> sessions;std::vector<JsonObject> finals, hide, ordinary;bool active=false,failToast=false,failAudio=false;
      {Lock lock;auto root=Read();auto before=root.Stringify();failToast=!testStatePath.empty()&&root.GetNamedBoolean(L"failToast",false);failAudio=!testStatePath.empty()&&root.GetNamedBoolean(L"failAudio",false);auto diagnostics=root.GetNamedObject(L"diagnostics",JsonObject());diagnostics.SetNamedValue(L"workerPid",Num(GetCurrentProcessId()));root.SetNamedValue(L"diagnostics",diagnostics);Diagnostic(root,L"workerStart",S_OK);
        auto course = root.GetNamedObject(L"session", JsonObject());
        if (course.HasKey(L"phase")) {
          Advance(course);
          QuietActive(root, course, ordinary);
          if (ClaimFinalNotification(course)) finals.push_back(course);
        }
        auto deadlines=DeadlineSessions(root);auto pending=root.GetNamedArray(L"pending",JsonArray());JsonArray retained;
        for (auto raw : deadlines) QuietActive(root, raw.GetObject(), ordinary);
        for(auto v:pending){auto r=v.GetObject();auto at=N(r,L"fireAtMillis");if(at>Now()){retained.Append(r);continue;}
          auto length=std::clamp(N(r.GetNamedObject(L"strong"),L"durationSeconds",30),5LL,300LL)*1000;if(Now()>=at+length*3+30000)continue;
          if (ExamBlocks(root, r)) { ordinary.push_back(r); continue; }
          if(DeadlineRecord(r)){bool exists=false;for(auto raw:deadlines)if(raw.GetObject().GetNamedString(L"id")==r.GetNamedString(L"key"))exists=true;if(!exists){auto ddl=NewDeadlineSession(r);AdvanceDeadline(ddl);deadlines.Append(ddl);}}
          else if(!Active(course))course=NewSession(r);else MergeRecord(course, r);
          Diagnostic(root,L"trigger",S_OK,r.GetNamedString(L"key").c_str());
        }
        root.SetNamedValue(L"deadlineSessions",deadlines);root.SetNamedValue(L"pending",retained);if(OrbitVisible(root,true))ConfirmDeadlines(root, &hide);
        if(course.HasKey(L"phase")){Advance(course);root.SetNamedValue(L"session",course);sessions.push_back(course);}for(auto raw:deadlines)sessions.push_back(raw.GetObject());
        if (root.HasKey(L"attendanceSession")) {
          auto attendance = root.GetNamedObject(L"attendanceSession");
          QuietActive(root, attendance, ordinary);
          if (!Active(attendance)) root.Remove(L"attendanceSession");
          else sessions.insert(sessions.begin(), attendance);
        }
        for (auto session : sessions) {
          if (Active(session)) active = true;
          else if (ClaimFinalNotification(session)) finals.push_back(session);
        }
        auto earliest = Earliest(retained);
        if (!active && earliest > 0 && earliest <= Now() + 1500) active = true;
        if (!active) RequestTask(root);
        for(auto entry:root.GetNamedArray(L"reposts",JsonArray())){auto id=static_cast<int>(entry.GetNumber());shown.erase(id);retries.erase(id);}if(root.HasKey(L"reposts"))root.Remove(L"reposts");if(before!=root.Stringify())Write(root);
      }
      for (auto record : hide) HideRecord(record);
      JsonObject sound;for(auto session:sessions)if(Ringing(session)&&session.GetNamedObject(L"settings").GetNamedBoolean(L"soundEnabled",true)){sound=session;break;}
      std::wstring soundKey;std::wstring recordKey;
      if(sound.HasKey(L"records")){recordKey=sound.GetNamedArray(L"records").GetObjectAt(0).GetNamedString(L"key").c_str();soundKey=std::wstring(sound.GetNamedString(L"id").c_str())+L":"+std::to_wstring(N(sound,L"round"));}
      if(testStatePath.empty())SetReminderAudioActive(std::any_of(sessions.begin(),sessions.end(),[](JsonObject session){return Ringing(session);}));
      if(soundKey!=previousSound){player.Stop();fallback=false;waveFallback=false;reportedPlaying=false;
        if(!soundKey.empty()){auto settings=sound.GetNamedObject(L"settings");auto configured=settings.GetNamedObject(L"sound",JsonObject());auto path=configured.GetNamedString(L"kind",L"system")==L"file"?std::wstring(configured.GetNamedString(L"value").c_str()):SystemReminderSound(static_cast<int>(N(settings,L"windowsSound",1)));
          auto hr=failAudio?E_FAIL:player.Start(path,true);if(FAILED(hr)){Report(L"audioFallback",hr,recordKey);fallback=true;hr=failAudio?E_FAIL:player.Start(SystemReminderSound(static_cast<int>(N(settings,L"windowsSound",1))),true);}if(FAILED(hr))Report(L"audio",hr,recordKey);
        }previousSound=soundKey;
      }
      player.Tick();if(!soundKey.empty()&&FAILED(player.Error())&&!fallback){Report(L"audioFallback",player.Error(),recordKey);fallback=true;auto hr=player.Start(SystemReminderSound(static_cast<int>(N(sound.GetNamedObject(L"settings"),L"windowsSound",1))),true);if(FAILED(hr))Report(L"audio",hr,recordKey);}
      if(!soundKey.empty()&&fallback&&FAILED(player.Error())&&!waveFallback&&!failAudio){waveFallback=true;Report(L"audioFallback",player.Error(),recordKey);player.StartWave(SystemReminderSound(static_cast<int>(N(sound.GetNamedObject(L"settings"),L"windowsSound",1))),true);}
      if(!soundKey.empty()&&FAILED(player.Error()))Report(L"audio",player.Error(),recordKey);
      if(!soundKey.empty()&&player.Playing()&&!reportedPlaying){Report(L"audio",S_OK,recordKey);reportedPlaying=true;}
      // Forget toasts hidden by strongOpen so timeout/leave can post them again.
      std::map<int,JsonObject> records;for(auto session:sessions)if(!session.GetNamedBoolean(L"attendance",false) && NeedsToast(session))for(auto raw:session.GetNamedArray(L"records")){auto r=raw.GetObject();records.emplace(static_cast<int>(N(r,L"notificationId")),r);}
      for(auto it=shown.begin();it!=shown.end();){if(!records.count(it->first)){try{if(notifier)notifier.Hide(it->second);}catch(...) {}retries.erase(it->first);it=shown.erase(it);}else ++it;}
      for(auto& item:records){auto id=item.first;if(shown.count(id)||retries[id]>Now())continue;auto r=item.second;auto key=std::wstring(r.GetNamedString(L"key").c_str());
        try{if(failToast)throw winrt::hresult_error(E_FAIL);if(!notifier)notifier=ToastNotificationManager::CreateToastNotifier(appId);if(notifier.Setting()!=NotificationSetting::Enabled)throw winrt::hresult_error(E_ACCESSDENIED);
          auto xml=winrt::to_string(r.GetNamedString(L"xml"));auto from=xml.find("<audio ");auto end=xml.find("/>",from);if(from!=std::string::npos&&end!=std::string::npos)xml.replace(from,end+2-from,"<audio silent=\"true\"/>");
          winrt::Windows::Data::Xml::Dom::XmlDocument document;document.LoadXml(winrt::to_hstring(xml));ToastNotification toast(document);toast.Tag(winrt::to_hstring(std::to_string(id)));toast.Group(L"orbit_strong");
          toast.Failed([key](const auto&,const ToastFailedEventArgs& args){Report(L"toast",args.ErrorCode(),key);});
          toast.Dismissed([id](const auto&,const ToastDismissedEventArgs& args){if(args.Reason()!=ToastDismissalReason::UserCanceled)return;std::thread([id](){std::this_thread::sleep_for(std::chrono::seconds(2));try{Lock lock;auto root=Read();std::vector<JsonObject> states{root.GetNamedObject(L"session",JsonObject())};for(auto raw:DeadlineSessions(root))states.push_back(raw.GetObject());bool exists=false;for(auto state:states)if(Active(state))for(auto raw:state.GetNamedArray(L"records",JsonArray()))if(N(raw.GetObject(),L"notificationId")==id)exists=true;if(exists){auto reposts=root.GetNamedArray(L"reposts",JsonArray());reposts.Append(Num(id));root.SetNamedValue(L"reposts",reposts);Write(root);}}catch(...) {}}).detach();});
          notifier.Show(toast);shown.emplace(id,toast);Report(L"toastSubmitted",S_OK,key);
        }catch(const winrt::hresult_error& error){Report(L"toast",error.code(),key);retries[id]=Now()+2000;}catch(...){Report(L"toast",E_FAIL,key);retries[id]=Now()+2000;}
      }
      // A successful Show only accepts the request. Confirm delivery through Windows history.
      try{if(notifier)for(auto delivered:ToastNotificationManager::History().GetHistory(appId))if(delivered.Group()==L"orbit_strong"){
        auto id=std::stoi(winrt::to_string(delivered.Tag()));if(shown.count(id)&&records.count(id))Report(L"toast",S_OK,records.at(id).GetNamedString(L"key").c_str());
      }}catch(...) {}
      for (auto record : ordinary) {
        try { ShowOrdinary(record, notifier); }
        catch (...) { Report(L"examNotification", E_FAIL); }
      }
      for (auto session : finals) SubmitFinalNotification(session, notifier);
      if (!active) {
        RefreshWorkerTask();
        break;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
  }catch(const winrt::hresult_error& error){Report(L"workerExit",error.code());exitCode=1;}catch(...){Report(L"workerExit",E_FAIL);exitCode=1;}
  player.Stop();if(testStatePath.empty())SetReminderAudioActive(false);for(auto& item:shown){try{if(notifier)notifier.Hide(item.second);}catch(...) {}}
  }ReleaseMutex(worker);CloseHandle(worker);CoUninitialize();return exitCode;
}

int RunStrongReminderSelfTest(){
  CoInitializeEx(nullptr,COINIT_MULTITHREADED);
  int result=0;
  int stage=1;
  try {
    auto check=[](bool condition){if(!condition)throw std::runtime_error("Native deadline assertion failed");};
    check(RunReminderPreviewSelfTest());
    check(RunReminderPathSelfTest());
    {
      // Use the same I/O, mutex and worker entry point as the application.
      // Only the OS toast sink and task registration are simulated.
      std::error_code error;
      auto dir = std::filesystem::temp_directory_path(error);
      check(!error);
      testStatePath = (dir / (L"Orbit " + std::to_wstring(GetCurrentProcessId()) + L"-" +
                              std::to_wstring(GetTickCount64()) + L".final-self-test.json")).wstring();
      const auto path = testStatePath;
      testClock = 100000;
      auto fails = [](auto operation) {
        try { operation(); } catch (...) { return true; }
        return false;
      };
      stage=2;
      check(Read().GetNamedArray(L"pending").Size() == 0);
      auto state = JsonObject::Parse(LR"({
        "pending":[{"key":"future","fireAtMillis":300000}],
        "deadlineEvents":[{"id":"receipt"}]
      })");
      Write(state);
      const auto original = ReadBytes(path);
      auto changed = Read();
      changed.SetNamedValue(L"pending", JsonArray());
      stage=3;
      check(fails([&] { Write(changed, 7); }));
      check(ReadBytes(path) == original && !ReadBytes(path + L".tmp"));
      stage=4;
      check(SetFileAttributesW(path.c_str(), FILE_ATTRIBUTE_READONLY) != FALSE);
      const bool rejected = fails([&] { Write(changed); });
      check(SetFileAttributesW(path.c_str(), FILE_ATTRIBUTE_NORMAL) != FALSE);
      check(rejected && ReadBytes(path) == original);
      {
        winrt::handle exclusive(CreateFileW(path.c_str(), GENERIC_READ, 0, nullptr,
                                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
        check(exclusive && fails([] { Read(); }));
      }
      check(ReadBytes(path) == original);
      stage=5;
      ReplaceStateFile(path, "{bad json");
      ReplaceStateFile(path + L".bak", R"({"pending":null})");
      check(fails([] { Read(); }) && fails([&] { Write(changed); }));
      check(ReadBytes(path) == "{bad json");
      ReplaceStateFile(path + L".bak", *original);
      stage=6;
      auto restored = Read();
      check(restored.GetNamedArray(L"pending").Size() == 1);
      check(restored.GetNamedArray(L"deadlineEvents").GetObjectAt(0).GetNamedString(L"id") == L"receipt");
      check(ReadBytes(path + L".corrupt.100000") == "{bad json");
      check(!restored.GetNamedObject(L"diagnostics").GetNamedObject(L"stateRecovery").GetNamedBoolean(L"ok"));

      // A blocked state lock must not block or duplicate the activation post.
      stage=7;
      winrt::handle posted(CreateEventW(nullptr, TRUE, FALSE, nullptr));
      std::thread ui;
      bool returned;
      {
        Lock lock;
        ui = std::thread([&] {
          for (int i = 0; i < 20; ++i) QueueStrongReminderWindow(GetDesktopWindow(), true);
          SetEvent(posted.get());
        });
        returned = WaitForSingleObject(posted.get(), 1000) == WAIT_OBJECT_0;
      }
      ui.join();
      bool idle = false;
      for (int i = 0; i < 200 && !idle; ++i) {
        Sleep(5);
        std::lock_guard<std::mutex> guard(windows.mutex);
        idle = !windows.running;
      }
      check(returned && idle && !Read().HasKey(L"appWindow"));
      stage=8;
      std::vector<long long> scheduled;
      RefreshWorkerTask([&](long long at) {
        scheduled.push_back(at);
        if (scheduled.size() == 1) {
          // A separate thread must be able to supersede the RPC while it
          // is running. Reacquiring a Windows mutex here would be recursive.
          bool superseded = false;
          std::thread writer([&] {
            const auto hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
            if (FAILED(hr)) return;
            try {
              Lock lock;
              auto next = Read();
              next.SetNamedValue(L"pending", JsonArray());
              RequestTask(next);
              Write(next);
              superseded = true;
            } catch (...) {}
            CoUninitialize();
          });
          writer.join();
          check(superseded);
        }
        return S_OK;
      });
      check(scheduled == std::vector<long long>{300000, 0});

      stage=9;
      testClock = -1;
      auto terminal = JsonObject::Parse(LR"({
        "id":"deadline","phase":"ringing","records":[{"key":"deadline"}]
      })");
      terminal.SetNamedValue(L"expiresAt", Num(Now() - 1));
      auto history = JsonObject::Parse(terminal.Stringify());
      Put(history, L"id", L"legacy");
      Put(history, L"phase", L"unconfirmed");
      JsonArray deadlines;
      deadlines.Append(terminal);
      deadlines.Append(history);
      state = Read();
      state.SetNamedValue(L"deadlineSessions", deadlines);
      Write(state);
      // Each worker has a fresh address space. Deliberately deny the parent
      // access to its diagnostics after CreateProcessW has returned.
      for (int run = 0; run < 3; ++run) {
        stage=10;
        winrt::handle child;
        DWORD before = 0, after = 0;
        {
          Lock lock;
          // Permit the diagnostic read but deny replacement of the file.
          winrt::handle reader(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
          PROCESS_INFORMATION info{};
          check(SUCCEEDED(CreateWorker(info)));
          HANDLE copy = nullptr;
          check(DuplicateHandle(GetCurrentProcess(), info.hProcess, GetCurrentProcess(), &copy,
                                0, FALSE, DUPLICATE_SAME_ACCESS) != FALSE);
          child.attach(copy);
          stage=11;
          // Measure the diagnostic call itself. CreateProcess may lazily
          // initialize additional process-wide Windows resources.
          check(GetProcessHandleCount(GetCurrentProcess(), &before) != FALSE);
          check(fails([&] { RecordWorkerStart(info); }));
          stage=12;
          check(GetProcessHandleCount(GetCurrentProcess(), &after) && after + 2 == before);
        }
        stage=13;
        check(WaitForSingleObject(child.get(), 15000) == WAIT_OBJECT_0);
        DWORD code = 1;
        check(GetExitCodeProcess(child.get(), &code) && code == 0);
        stage=14;
        state = Read();
        check(N(state, L"testFinalCount") == 1);
        auto final = state.GetNamedArray(L"deadlineSessions").GetObjectAt(0).GetNamedObject(L"finalNotification");
        check(final.GetNamedString(L"sessionId") == L"deadline" && final.GetNamedString(L"status") == L"submitted");
        check(state.GetNamedArray(L"deadlineEvents").Size() == 1);
      }
      stage = 40;
      testClock = 100000;
      auto job = JsonObject::Parse(LR"({
        "key":"course","payload":"class","fireAtMillis":100000,"notificationId":45,
        "title":"A & B","body":"<exam>","strong":{"durationSeconds":30,"soundEnabled":false}
      })");
      StrongCommand("strongExamWindows", R"([{"startAtMillis":220000,"endAtMillis":500000}])");
      state = Read();
      check(ExamBlocks(state, job));
      check(!ExamOverlap(state, 100000, 219999));
      check(ExamOverlap(state, 500000, 500001) && !ExamOverlap(state, 500001, 500002));
      auto preview = JsonObject::Parse(job.Stringify());
      Put(preview, L"payload", L"test_strong_reminder");
      check(!ExamBlocks(state, preview));
      auto mixed = NewSession(job);
      Put(preview, L"key", L"preview");
      MergeRecord(mixed, preview);
      std::vector<JsonObject> ordinary;
      QuietActive(state, mixed, ordinary);
      check(ordinary.size() == 1 && Active(mixed) && mixed.GetNamedArray(L"records").Size() == 1);

      stage = 41;
      auto ddl = JsonObject::Parse(job.Stringify());
      Put(ddl, L"key", L"ddl");
      Put(ddl, L"acknowledgementMode", L"openApp");
      Put(ddl, L"normalXml", LR"(<toast><visual><binding template="ToastGeneric"><text>DDL</text></binding></visual></toast>)");
      auto roll = JsonObject::Parse(job.Stringify());
      roll.SetNamedValue(L"until", Num(130000));
      state.SetNamedValue(L"attendanceSession", NewAttendanceSession(roll));
      state.SetNamedValue(L"session", NewSession(job));
      JsonArray running, due;
      running.Append(NewDeadlineSession(ddl));
      auto late = JsonObject::Parse(job.Stringify());
      Put(late, L"key", L"late");
      due.Append(late);
      state.SetNamedValue(L"deadlineSessions", running);
      state.SetNamedValue(L"pending", due);
      Write(state);
      StrongCommand("strongExamWindows", R"([{"startAtMillis":100000,"endAtMillis":500000}])");
      check(RunStrongReminderWorker() == 0);
      state = Read();
      check(!state.HasKey(L"attendanceSession") && state.GetNamedArray(L"pending").Size() == 0);
      check(!Active(state.GetNamedObject(L"session")));
      check(!Active(state.GetNamedArray(L"deadlineSessions").GetObjectAt(0)));
      check(N(state, L"testOrdinaryCount") == 3);
      StrongCommand("strongExamWindows", "[]");
      check(!ExamBlocks(Read(), job));
      check(RunStrongReminderWorker() == 0 && N(Read(), L"testOrdinaryCount") == 3);
    }
    stage=15;
    auto fresh=[](){JsonObject r,settings;settings.SetNamedValue(L"durationSeconds",Num(30));settings.SetNamedValue(L"prepareSeconds",Num(15));settings.SetNamedValue(L"answerSeconds",Num(30));r.SetNamedValue(L"strong",settings);r.SetNamedValue(L"fireAtMillis",Num(100000));Put(r,L"key",L"test");return NewSession(r);};
    testClock=100000;auto s=fresh();check(N(s,L"expiresAt")==220000);OpenSession(s);check(N(s,L"prepareDeadline")==115000);
    testClock=110000;OpenSession(s);check(N(s,L"prepareDeadline")==115000);check(N(s,L"expiresAt")==220000);
    BeginSession(s);check(N(s,L"answerDeadline")==140000);testClock=120000;BeginSession(s);check(N(s,L"answerDeadline")==140000);
    // A live attempt consumes no ring rounds. The clock and absolute cap
    // continue to run, but no 15s gap is scheduled until ringing resumes.
    testClock=139999;Advance(s);check(s.GetNamedString(L"phase")==L"task");check(N(s,L"nextRoundAt")==0);
    testClock=140000;Advance(s);check(s.GetNamedString(L"phase")==L"timeout");check(N(s,L"round")==2);check(N(s,L"roundEnd")==170000);
    testClock=219000;BeginSession(s);check(N(s,L"answerDeadline")==220000);testClock=220000;Advance(s);check(s.GetNamedString(L"phase")==L"unconfirmed");check(!Active(s));
    testClock=100000;s=fresh();for(auto time:{130000LL,145000LL,175000LL,190000LL}){testClock=time;Advance(s);}check(N(s,L"round")==3);testClock=220000;Advance(s);check(!Active(s));
    {
      // Immediate retries can reach ring 3 before the absolute cap. Crossing
      // its end in a valid attempt must not interrupt that attempt.
      testClock = 100000;
      auto challenge = NewSession(JsonObject::Parse(LR"({
        "key":"short", "fireAtMillis":100000,
        "strong":{"durationSeconds":5,"prepareSeconds":10,"answerSeconds":10}
      })"));
      OpenSession(challenge);
      testClock = 109999;
      Advance(challenge);
      check(challenge.GetNamedString(L"phase") == L"ready" && !NeedsToast(challenge));
      check(N(challenge, L"round") == 1 && N(challenge, L"nextRoundAt") == 0);
      testClock = 110000;
      Advance(challenge);
      check(challenge.GetNamedString(L"phase") == L"timeout" && Ringing(challenge));
      check(N(challenge, L"round") == 2);
      BeginSession(challenge);
      auto expected = ArithmeticAnswer(challenge.GetNamedArray(L"tasks").GetObjectAt(0));
      ApplyChallengeCommand(challenge, "strongAnswer", std::to_string(expected + 1));
      check(challenge.GetNamedBoolean(L"wrong"));
      testClock = 120000;
      ApplyChallengeCommand(challenge, "strongAnswer", std::to_string(expected));
      check(N(challenge, L"progress") == 0 && N(challenge, L"round") == 3);
      check(challenge.GetNamedString(L"phase") == L"timeout" && NeedsToast(challenge));
      BeginSession(challenge);
      check(!challenge.GetNamedBoolean(L"wrong") && N(challenge, L"answerDeadline") == 130000);
      testClock = 129999;
      ApplyChallengeCommand(challenge, "strongAnswer", std::to_string(expected), "short");
      check(N(challenge, L"progress") == 1 && challenge.GetNamedString(L"phase") == L"task");
      testClock = 130000;
      Advance(challenge);
      check(challenge.GetNamedString(L"phase") == L"unconfirmed" && N(challenge, L"expiresAt") == 145000);
      check(!ApplyChallengeCommand(challenge, "strongEmergency", ""));

      testClock = 130000;
      auto gap = fresh();
      Advance(gap);
      check(N(gap, L"nextRoundAt") == 145000);
      OpenSession(gap);
      BeginSession(gap);
      testClock = 145001;
      Advance(gap);
      check(N(gap, L"round") == 1 && !Ringing(gap));
      ApplyChallengeCommand(gap, "strongLeave", "");
      check(N(gap, L"round") == 2 && Ringing(gap) && N(gap, L"expiresAt") == 220000);
      ApplyChallengeCommand(gap, "strongLeave", "");
      check(N(gap, L"round") == 2);
    }
    {
      testClock = 100000;
      auto mixed = fresh();
      auto tasks = JsonArray::Parse(LR"([
        {"type":"arithmetic","a":7,"b":3,"choices":[10.5,"10",1e40]},
        {"type":"sequence","numbers":[4,3,1,2]},
        {"type":"arithmetic","a":8,"b":8,"subtract":true,"choices":null,"numbers":null}
      ])");
      mixed.SetNamedValue(L"tasks", tasks);
      ApplyChallengeCommand(mixed, "strongBegin", "", "stale");
      check(mixed.GetNamedString(L"phase") == L"ringing");
      ApplyChallengeCommand(mixed, "strongBegin", "", "test");
      for (auto bad : {"","-1","10x"," 10","10.5","2147483648","999999999999999999999"}) {
        check(!ApplyChallengeCommand(mixed, "strongAnswer", bad));
        check(N(mixed, L"progress") == 0 && !mixed.GetNamedBoolean(L"wrong"));
      }
      ApplyChallengeCommand(mixed, "strongAnswer", "10");
      check(mixed.GetNamedBoolean(L"wrong") && N(mixed, L"progress") == 0);
      tasks.GetObjectAt(0).SetNamedValue(L"choices", JsonArray::Parse(L"[10,11,12]"));
      ApplyChallengeCommand(mixed, "strongAnswer", "10", "stale");
      check(N(mixed, L"progress") == 0 && !ApplyChallengeCommand(mixed, "strongEmergency", "", "stale"));
      ApplyChallengeCommand(mixed, "strongAnswer", "10", "test");
      check(N(mixed, L"taskIndex") == 1 && mixed.GetNamedArray(L"numbers").Size() == 4);
      AnswerSession(mixed, 1);
      AnswerSession(mixed, 1);
      check(N(mixed, L"taskProgress") == 1 && !mixed.GetNamedBoolean(L"wrong"));
      for (int step = 2; step <= 4; ++step) AnswerSession(mixed, step);
      check(N(mixed, L"taskIndex") == 2 && N(mixed, L"taskProgress") == 0);
      check(mixed.GetNamedArray(L"numbers").Size() == 0);
      check(ApplyChallengeCommand(mixed, "strongAnswer", "0"));
      check(!ApplyChallengeCommand(mixed, "strongAnswer", "0"));
    }
    {
      auto legacy = fresh();
      BeginSession(legacy);
      legacy.SetNamedValue(L"taskIndex", Num(4294967296LL));
      AnswerSession(legacy, static_cast<int>(ArithmeticAnswer(legacy.GetNamedArray(L"tasks").GetObjectAt(0))));
      check(N(legacy, L"progress") == 0);
      legacy.SetNamedValue(L"tasks", JsonArray());
      legacy.SetNamedValue(L"questions", JsonArray::Parse(LR"([{"a":10,"b":4,"subtract":true}])"));
      legacy.SetNamedValue(L"progress", Num(3));
      AnswerSession(legacy, 6);
      check(N(legacy, L"progress") == 3);
      legacy.SetNamedValue(L"progress", Num(0));
      legacy.SetNamedValue(L"tasks", JsonValue::CreateNullValue());
      check(ApplyChallengeCommand(legacy, "strongAnswer", "6"));
      legacy = fresh();
      legacy.Remove(L"tasks");
      Put(legacy.GetNamedObject(L"settings"), L"dismissTask", L"sequence");
      legacy.SetNamedValue(L"numbers", JsonArray::Parse(L"[2,4,1,3]"));
      BeginSession(legacy);
      for (int round = 0; round < 2; ++round) {
        for (int i = 1; i <= 4; ++i) AnswerSession(legacy, i);
        check(legacy.GetNamedArray(L"numbers").Size() == 4);
      }
      check(legacy.GetNamedString(L"phase") == L"completed");

      auto merged = fresh();
      BeginSession(merged);
      auto original = merged.GetNamedArray(L"tasks").Stringify();
      auto jobs = JsonArray::Parse(LR"([
        {"key":"a","ruleId":"R","sessionId":"A"},
        {"key":"b","ruleId":"R","sessionId":"B"},
        {"key":"c","ruleId":"S","sessionId":"A"},
        {"key":"d","ruleId":null,"sessionId":null,"acknowledgementMode":null}
      ])");
      check(!DeadlineRecord(jobs.GetObjectAt(3)));
      for (uint32_t i : {0u,1u,1u,3u}) MergeRecord(merged, jobs.GetObjectAt(i));
      check(merged.GetNamedArray(L"records").Size() == 4);
      check(merged.GetNamedArray(L"tasks").Stringify() == original && N(merged, L"expiresAt") == 220000);
      check(ApplyChallengeCommand(merged, "strongEmergency", "", "test"));
      auto retained = UnacknowledgedJobs(jobs, merged);
      check(retained.Size() == 2 && retained.GetObjectAt(0).GetNamedString(L"key") == L"c");
    }
    for(auto count:{1LL,2LL,10LL})for(bool sequence:{false,true}){
      testClock=100000;JsonObject r,settings;settings.SetNamedValue(L"arithmeticRounds",Num(count));settings.SetNamedValue(L"sequenceRounds",Num(count));Put(settings,L"dismissTask",sequence?L"sequence":L"arithmetic");r.SetNamedValue(L"strong",settings);r.SetNamedValue(L"fireAtMillis",Num(testClock));Put(r,L"key",L"round-test");auto task=NewSession(r);check(task.GetNamedArray(L"tasks").Size()==count);OpenSession(task);BeginSession(task);
      auto total=sequence?count*6:count;
      for(long long step=0;step<total;step++){
        int expected=static_cast<int>(step%6+1);if(!sequence){auto q=task.GetNamedArray(L"questions").GetObjectAt(static_cast<uint32_t>(step));expected=static_cast<int>(ArithmeticAnswer(q));}
        AnswerSession(task,expected+100);check(N(task,L"progress")==step);check(task.GetNamedString(L"phase")==L"task");AnswerSession(task,expected);check(N(task,L"progress")==step+1);check(task.GetNamedString(L"phase")==((step+1==total)?L"completed":L"task"));
      }
    }
    for(auto mode:{L"arithmetic",L"sequence",L"mixed"})for(auto difficulty:{L"simple",L"medium",L"hard"})for(auto answerMode:{L"input",L"choice3",L"choice6"})for(int count:{4,25}) {
      testClock=100000;JsonObject record,config;Put(config,L"dismissTask",mode);Put(config,L"arithmeticDifficulty",difficulty);Put(config,L"arithmeticAnswerMode",answerMode);
      config.SetNamedValue(L"mixedRounds",Num(10));config.SetNamedValue(L"sequenceRounds",Num(10));config.SetNamedValue(L"arithmeticRounds",Num(10));config.SetNamedValue(L"sequenceNumberCount",Num(count));
      record.SetNamedValue(L"strong",config);record.SetNamedValue(L"fireAtMillis",Num(testClock));Put(record,L"key",L"mixed-test");auto task=NewSession(record);OpenSession(task);BeginSession(task);
      auto taskList=task.GetNamedArray(L"tasks");check(taskList.Size()==10);auto stableTasks=taskList.Stringify();auto deadline=N(task,L"answerDeadline");
      for(uint32_t index=0;index<taskList.Size();++index) {
        auto q=taskList.GetObjectAt(index);bool sequence=q.GetNamedString(L"type")==L"sequence";
        if(sequence) {std::set<int> numbers;for(auto raw:q.GetNamedArray(L"numbers"))numbers.insert(static_cast<int>(raw.GetNumber()));check(numbers.size()==static_cast<size_t>(count));check(*numbers.begin()==1&&*numbers.rbegin()==count);}
        else {auto op=q.GetNamedString(L"operator");auto a=N(q,L"a"),b=N(q,L"b");
          if(std::wstring(difficulty)==L"simple")check(op!=L"multiply"&&a>=10&&a<=89&&b>=1&&b<=9);
          else if(std::wstring(difficulty)==L"hard"&&op!=L"multiply")check(a>=100&&a<=999&&b>=100&&b<=999);
          else check(a>=10&&a<=99&&b>= (op==L"multiply"&&std::wstring(difficulty)==L"medium"?2:10)&&b<= (op==L"multiply"&&std::wstring(difficulty)==L"medium"?9:99));
          auto choices=q.GetNamedArray(L"choices");check(choices.Size()==(std::wstring(answerMode)==L"choice3"?3u:std::wstring(answerMode)==L"choice6"?6u:0u));std::set<long long> distinct;for(auto raw:choices)distinct.insert(static_cast<long long>(raw.GetNumber()));check(distinct.size()==choices.Size());if(choices.Size())check(distinct.count(ArithmeticAnswer(q))==1);
        }
        for(int step=1;step<=(sequence?count:1);++step) {
          AnswerSession(task,-1);check(N(task,L"taskIndex")==index);check(task.GetNamedArray(L"tasks").Stringify()==stableTasks);
          AnswerSession(task,sequence?step:static_cast<int>(ArithmeticAnswer(q)));check(N(task,L"answerDeadline")==deadline);
          check(task.GetNamedString(L"phase")==((index+1==taskList.Size()&&step==(sequence?count:1))?L"completed":L"task"));
        }
      }
    }
    testClock=100000;
    JsonObject root,r,settings;settings.SetNamedValue(L"durationSeconds",Num(30));r.SetNamedValue(L"strong",settings);r.SetNamedValue(L"fireAtMillis",Num(testClock));r.SetNamedValue(L"leadMinutes",Num(60));Put(r,L"key",L"ddl-key");Put(r,L"deadlineId",L"ddl");Put(r,L"acknowledgementMode",L"openApp");
    auto ddl=NewDeadlineSession(r);check(!ddl.HasKey(L"questions")&&!ddl.HasKey(L"tasks"));check(DeadlineRecord(r));check(Ringing(ddl));
    r.SetNamedValue(L"until", Num(testClock + 8000));
    auto attendance = NewAttendanceSession(r);
    check(Ringing(attendance) && !attendance.HasKey(L"tasks") && !attendance.HasKey(L"questions"));
    testClock += 8000;
    check(!Active(attendance));
    testClock -= 8000;
    auto course=fresh();OpenSession(course);BeginSession(course);root.SetNamedValue(L"session",course);JsonArray sessions;sessions.Append(ddl);root.SetNamedValue(L"deadlineSessions",sessions);
    auto courseBefore=course.Stringify();auto expiry=N(ddl,L"expiresAt");
    testClock=130000;AdvanceDeadline(ddl);check(!Ringing(ddl));check(N(ddl,L"round")==1);
    testClock=145000;AdvanceDeadline(ddl);check(Ringing(ddl));check(N(ddl,L"round")==2);check(N(ddl,L"expiresAt")==expiry);
    ConfirmDeadlines(root);check(!Active(ddl));check(root.GetNamedArray(L"deadlineEvents").Size()==1);check(course.Stringify()==courseBefore);
    ConfirmDeadlines(root);check(root.GetNamedArray(L"deadlineEvents").Size()==1);
    testClock=190000;auto another=NewDeadlineSession(r);AdvanceDeadline(another);check(N(another,L"round")==3);check(N(another,L"expiresAt")==expiry);
    testClock=220000;AdvanceDeadline(another);check(!Active(another));check(another.GetNamedString(L"phase")==L"unconfirmed");Put(another,L"phase",L"cancelled");testClock=110000;check(!Active(another));
    testClock=100000;s=fresh();Put(s,L"phase",L"completed");testClock=500000;Advance(s);check(s.GetNamedString(L"phase")==L"completed");OpenSession(s);check(!s.GetNamedBoolean(L"opened",false));
  }catch(...){result=stage;}
  if (!testStatePath.empty()) {
    for (auto suffix : {L"", L".bak", L".tmp", L".bak.tmp", L".corrupt.100000"}) {
      DeleteFileW((testStatePath + suffix).c_str());
    }
    testStatePath.clear();
  }
  testClock=-1;CoUninitialize();return result;
}

void SetStrongReminderTestState(const std::wstring& path){testStatePath=path;}
int RunStrongReminderOSSelfTest(const std::wstring& path){
  CoInitializeEx(nullptr,COINIT_MULTITHREADED);testStatePath=path;testSchedule=path.find(L"scheduled")!=std::wstring::npos;int result=1;
  bool failToast=path.find(L"notify-failure")!=std::wstring::npos;bool failAudio=path.find(L"audio-failure")!=std::wstring::npos;bool missingAudio=path.find(L"missing-audio")!=std::wstring::npos;
  try{
    JsonObject root;root.SetNamedValue(L"pending",JsonArray());root.SetNamedValue(L"failToast",JsonValue::CreateBooleanValue(failToast));root.SetNamedValue(L"failAudio",JsonValue::CreateBooleanValue(failAudio));Write(root);
    JsonObject record,settings,sound;settings.SetNamedValue(L"durationSeconds",Num(5));settings.SetNamedValue(L"soundEnabled",JsonValue::CreateBooleanValue(true));
    if(missingAudio){Put(sound,L"kind",L"file");Put(sound,L"value",(path+L".missing.wav").c_str());settings.SetNamedValue(L"sound",sound);}
    record.SetNamedValue(L"strong",settings);record.SetNamedValue(L"fireAtMillis",Num(Now()+(testSchedule?3000:500)));record.SetNamedValue(L"notificationId",Num(1999991));record.SetNamedValue(L"alarmId",Num(1999991));
    Put(record,L"key",path.c_str());Put(record,L"payload",L"test_strong_reminder");
    Put(record,L"xml",L"<toast><visual><binding template=\"ToastGeneric\"><text>Orbit</text><text>Windows strong reminder self-test</text></binding></visual><audio silent=\"true\"/></toast>");
    StrongCommand("scheduleStrong",winrt::to_string(record.Stringify()));auto until=Now()+12000;
    while(Now()<until){auto diagnostics=JsonObject::Parse(winrt::to_hstring(StrongCommand("strongDiagnostics")));auto audio=diagnostics.GetNamedObject(L"audio",JsonObject());auto toast=diagnostics.GetNamedObject(L"toast",JsonObject());bool delivered=false;
      if(!failToast)try{for(auto notification:ToastNotificationManager::History().GetHistory(appId))if(notification.Tag()==L"1999991"&&notification.Group()==L"orbit_strong")delivered=true;}catch(...) {}
      if((failAudio?audio.HasKey(L"hr")&&!audio.GetNamedBoolean(L"ok",true):audio.GetNamedBoolean(L"ok",false))&&(failToast?toast.HasKey(L"hr")&&!toast.GetNamedBoolean(L"ok",true):toast.GetNamedBoolean(L"ok",false)&&delivered)&&(!missingAudio||diagnostics.HasKey(L"audioFallback"))){result=0;break;}
      std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    StrongCommand("stopStrongTests");for(int i=0;i<30;++i){auto diagnostics=JsonObject::Parse(winrt::to_hstring(StrongCommand("strongDiagnostics")));if(!diagnostics.GetNamedBoolean(L"workerAlive",false))break;std::this_thread::sleep_for(std::chrono::milliseconds(100));}
    auto finished=Read();auto output=winrt::to_string(finished.Stringify());std::ofstream file(path+L".result.json",std::ios::binary|std::ios::trunc);file<<output;
  }catch(...){try{StrongCommand("stopStrongTests");}catch(...) {}}
  if(testSchedule)ScheduleWorker(0);testSchedule=false;testStatePath.clear();CoUninitialize();return result;
}
