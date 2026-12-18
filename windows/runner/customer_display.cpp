#include "customer_display.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <algorithm>
#include <string>
#include <vector>

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using List = flutter::EncodableList;
constexpr wchar_t kClass[] = L"EazyPosCustomerWindow";
HWND cashier = nullptr;
HWND screen = nullptr;
bool preview = false;
bool arabic = false;
int owner = -1;
int pageIndex = 0;
std::wstring total;
std::vector<std::pair<std::wstring, std::wstring>> rows;

template <typename T>
T Read(const Map& data, const char* key) {
  auto it = data.find(Value(key));
  if (it == data.end()) return T{};
  auto value = std::get_if<T>(&it->second);
  return value ? *value : T{};
}

std::wstring Wide(const Map& data, const char* key) {
  auto s = Read<std::string>(data, key);
  int len = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
  if (len < 2) return {};
  std::wstring out(len, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, out.data(), len);
  out.pop_back();
  return out;
}

void Label(HDC dc, RECT box, const std::wstring& text, int size,
           COLORREF color, UINT flags, int weight = FW_SEMIBOLD) {
  HFONT font = CreateFontW(-size, 0, 0, 0, weight, FALSE, FALSE, FALSE,
      DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
      CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
  auto old = SelectObject(dc, font);
  SetTextColor(dc, color);
  DrawTextW(dc, text.c_str(), -1, &box, flags | DT_SINGLELINE |
      DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
  SelectObject(dc, old);
  DeleteObject(font);
}

void Paint(HDC dc, RECT bounds) {
  const int w = bounds.right, h = bounds.bottom;
  if (w < 1 || h < 1) return;
  const int unit = std::max(1, std::min(w / 22, h / 16));
  const int pad = unit;
  const int bottom = h - 3 * unit;
  const int line = 2 * unit;
  const auto green = RGB(5, 98, 84);
  const auto dark = RGB(15, 39, 36);
  const auto white = RGB(255, 255, 255);
  SetBkMode(dc, TRANSPARENT);
  auto fill = [&](RECT area, COLORREF color) {
    auto brush = CreateSolidBrush(color);
    FillRect(dc, &area, brush);
    DeleteObject(brush);
  };
  fill(bounds, white);
  fill({0,0,w,line}, dark);
  fill({0,bottom,w,h}, green);
  Label(dc, {pad,0,w-pad,line}, preview ? L"Eazy POS    /    Preview" : L"Eazy POS",
        unit, white, DT_LEFT);
  Label(dc, {pad,0,w-pad,line}, arabic ? L"طلبك" : L"Your order",
        unit, white, DT_RIGHT);
  if (rows.empty()) {
    Label(dc, {pad,line,w-pad,bottom}, arabic ? L"أهلاً وسهلاً" : L"Welcome",
          unit * 2, green, DT_CENTER);
  } else {
    const int count = static_cast<int>(rows.size());
    const int capacity = std::max(1, (bottom - line) / line);
    const int pages = (count + capacity - 1) / capacity;
    const int start = (pageIndex % pages) * capacity;
    for (int i = start; i < std::min(count, start + capacity); ++i) {
      const int y = line + (i - start) * line;
      if (i % 2 == 0) fill({0,y,w,y+line}, RGB(239,247,245));
      Label(dc, {pad,y,w-pad*6,y+line}, rows[i].first, unit, dark,
            arabic ? DT_RIGHT | DT_RTLREADING : DT_LEFT);
      Label(dc, {w-pad*6,y,w-pad,y+line}, rows[i].second + L" ×",
            unit, green, DT_RIGHT, FW_BOLD);
    }
  }
  Label(dc, {pad,bottom,w/3,h}, arabic ? L"الإجمالي" : L"Total", unit, white, DT_LEFT);
  Label(dc, {w/3,bottom,w-pad,h}, total, unit * 3 / 2, white, DT_RIGHT, FW_BOLD);
}

LRESULT CALLBACK DisplayProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_PAINT) {
    PAINTSTRUCT ps{};
    HDC dc = BeginPaint(hwnd, &ps);
    RECT area{};
    GetClientRect(hwnd, &area);
    Paint(dc, area);
    EndPaint(hwnd, &ps);
    return 0;
  }
  if (msg == WM_TIMER) {
    if (wp == 2 && preview) DestroyWindow(hwnd);
    if (wp == 1) {
      ++pageIndex;
      InvalidateRect(hwnd, nullptr, FALSE);
    }
    return 0;
  }
  if (msg == WM_DESTROY) screen = nullptr;
  if (preview && (msg == WM_LBUTTONDOWN || (msg == WM_KEYDOWN && wp == VK_ESCAPE))) {
    DestroyWindow(hwnd);
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

BOOL CALLBACK FindMonitor(HMONITOR monitor, HDC, LPRECT rect, LPARAM data) {
  if (monitor == MonitorFromWindow(cashier, MONITOR_DEFAULTTONEAREST)) return TRUE;
  *reinterpret_cast<RECT*>(data) = *rect;
  return FALSE;
}

bool Present(bool sample) {
  RECT rect{};
  EnumDisplayMonitors(nullptr, nullptr, FindMonitor, reinterpret_cast<LPARAM>(&rect));
  bool windowed = IsRectEmpty(&rect);
  if (screen && preview != sample) DestroyWindow(screen);
  preview = sample;
  if (windowed && !sample) {
    if (screen) DestroyWindow(screen);
    return false;
  }
  if (windowed) {
    GetWindowRect(cashier, &rect);
    InflateRect(&rect, -(rect.right-rect.left)/8, -(rect.bottom-rect.top)/8);
  }
  int w = rect.right-rect.left, h = rect.bottom-rect.top;
  if (!screen) {
    screen = CreateWindowExW(WS_EX_TOOLWINDOW | (sample ? 0 : WS_EX_NOACTIVATE),
        kClass, L"Eazy POS - Customer display",
        windowed ? WS_OVERLAPPEDWINDOW : WS_POPUP,
        rect.left, rect.top, w, h, nullptr, nullptr, GetModuleHandle(nullptr), nullptr);
    if (!screen) return false;
  }
  SetWindowPos(screen, HWND_TOPMOST, rect.left, rect.top, w, h,
               SWP_SHOWWINDOW | SWP_NOACTIVATE);
  pageIndex = std::max(0, static_cast<int>(rows.size()) - 1) /
      std::max(1, (h - 5 * std::max(1, std::min(w/22,h/16))) /
      (2 * std::max(1, std::min(w/22,h/16))));
  SetTimer(screen, 1, 5000, nullptr);
  if (sample) SetTimer(screen, 2, 15000, nullptr);
  InvalidateRect(screen, nullptr, FALSE);
  return true;
}
}  // namespace

void CloseCustomerDisplay() {
  if (screen) DestroyWindow(screen);
  owner = -1;
  rows.clear();
  total.clear();
}

void RefreshCustomerDisplay() {
  if (owner >= 0 && !preview) Present(false);
}

void RegisterCustomerDisplay(HWND hwnd, flutter::BinaryMessenger* messenger) {
  cashier = hwnd;
  WNDCLASSW wc{};
  wc.lpfnWndProc = DisplayProc;
  wc.hInstance = GetModuleHandle(nullptr);
  wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
  wc.lpszClassName = kClass;
  RegisterClassW(&wc);
  flutter::MethodChannel<Value> channel(messenger, "com.eazy.pos/customer_display",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([](const auto& call, auto result) {
    const auto& method = call.method_name();
    if (method == "isShowing") {
      result->Success(Value(!preview && IsWindowVisible(screen) != FALSE));
      return;
    }
    auto args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
    if (!args) { result->NotImplemented(); return; }
    int sender = Read<int>(*args, "owner");
    if (method == "clear") {
      if (sender == owner || sender == 0) CloseCustomerDisplay();
      result->Success();
    } else if (method == "preview" || method == "update") {
      arabic = Read<bool>(*args, "arabic");
      rows.clear();
      if (method == "preview") {
        owner = -1;
        rows.emplace_back(arabic ? L"قهوة" : L"Coffee", L"2");
        rows.emplace_back(arabic ? L"ماء" : L"Water", L"1");
        total = L"SAR 12.00";
        result->Success(Value(Present(true)));
      } else {
        owner = sender;
        total = Wide(*args, "total");
        for (auto& entry : Read<List>(*args, "items")) {
          if (auto item = std::get_if<Map>(&entry))
            rows.emplace_back(Wide(*item, "name"), Wide(*item, "quantity"));
        }
        Present(false);
        result->Success();
      }
    } else {
      result->NotImplemented();
    }
  });
}
