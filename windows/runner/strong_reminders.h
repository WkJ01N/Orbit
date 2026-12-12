#pragma once
#include <optional>
#include <string>
std::string StrongCommand(const std::string& command, const std::string& argument = "",
                          const std::optional<std::string>& session_id = std::nullopt);
void OpenStrongReminder();
int RunStrongReminderWorker();

int RunStrongReminderSelfTest();

void RegisterStrongReminderWindow(void* window);

void SetStrongReminderTestState(const std::wstring& path);
int RunStrongReminderOSSelfTest(const std::wstring& path);
