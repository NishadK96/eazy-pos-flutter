#pragma once
#include <windows.h>
#include <flutter/binary_messenger.h>
void RegisterCustomerDisplay(HWND hwnd, flutter::BinaryMessenger* messenger);
void CloseCustomerDisplay();
void RefreshCustomerDisplay();
