#include <winsock2.h>
#include <windows.h>
#include <commctrl.h>
#include <commdlg.h>

#include "Profiles.hpp"

#include <algorithm>
#include <atomic>
#include <charconv>
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <cwchar>
#include <exception>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <string_view>

namespace {

constexpr std::uint16_t DefaultPort = 6969;
constexpr std::size_t MaxUdpPayload = 65'507;
int moduleAnchor;
std::shared_ptr<const profiles::Values> effectSettings;

// DualSenseX v1.4.9 TriggerUpdate: controller 0, R2 (2), Resistance (13) or Normal (0).
constexpr char NormalPacket[] = R"({"instructions":[{"type":1,"parameters":[0,2,0]}]})";
constexpr char LeftResistancePacket[] = R"({"instructions":[{"type":1,"parameters":[0,1,13,3,3]}]})";
constexpr char LeftNormalPacket[] = R"({"instructions":[{"type":1,"parameters":[0,1,0]}]})";
// The v1.4.9 VibrateTrigger instruction (8) takes one vibration parameter.
constexpr char DamagePulsePacket[] = R"({"instructions":[{"type":1,"parameters":[0,1,8,36]}]})";
// CustomTriggerValue/RigidAB uses the Weapon effect. Zones 6 and 8 give mask 0x0140.
constexpr char GasDetentPacket[] = R"({"instructions":[{"type":1,"parameters":[0,2,12,4,64,1,6,0,0,0,0]}]})";
constexpr char BoostPacket[] = R"({"instructions":[{"type":1,"parameters":[0,2,8,24]}]})";
constexpr char RoarLeftPacket[] = R"({"instructions":[{"type":1,"parameters":[0,1,8,40]}]})";
constexpr char RoarRightPacket[] = R"({"instructions":[{"type":1,"parameters":[0,2,8,40]}]})";
constexpr char EngineHumPacket[] = R"({"instructions":[{"type":1,"parameters":[0,1,8,10]}]})";
constexpr char EngineHumFastPacket[] = R"({"instructions":[{"type":1,"parameters":[0,1,8,22]}]})";
constexpr char ClearBothPacket[] =
    R"({"instructions":[{"type":1,"parameters":[0,1,0]},{"type":1,"parameters":[0,2,0]}]})";

HMODULE BridgeModule(DWORD flags)
{
    HMODULE module = nullptr;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | flags,
        reinterpret_cast<LPCWSTR>(&moduleAnchor), &module);
    return module;
}

std::filesystem::path ModDirectory(HMODULE module)
{
    if (!module) {
        return {};
    }
    std::wstring path(32768, L'\0');
    const DWORD size = GetModuleFileNameW(module, path.data(), static_cast<DWORD>(path.size()));
    if (!size || size >= path.size()) {
        return {};
    }
    path.resize(size);
    return std::filesystem::path(path).parent_path().parent_path();
}

bool ReloadEffectSettings()
{
    const auto root = ModDirectory(BridgeModule(GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT));
    if (root.empty()) {
        return false;
    }
    const auto schema = profiles::ReadSchema(root / L"schema.json");
    if (!schema) {
        return false;
    }
    const auto path = root / L"config.json";
    const auto raw = profiles::ReadObject(path);
    const bool present = std::filesystem::exists(path);
    if (!raw && present && std::atomic_load(&effectSettings)) {
        return false;
    }
    auto values = profiles::Normalize(*schema, raw.value_or(profiles::Values{}));
    if (!raw && !present) {
        profiles::WriteObject(path, values, false);
    }
    std::atomic_store(&effectSettings, std::make_shared<const profiles::Values>(std::move(values)));
    return true;
}

double Slider(const char* key)
{
    const auto values = std::atomic_load(&effectSettings);
    if (values) {
        const auto found = values->find(key);
        if (found != values->end() && found->second.is<double>()) {
            return found->second.get<double>();
        }
    }
    return 0;
}

std::optional<std::uint16_t> ReadPortFile(const std::filesystem::path& portFile)
{
    std::ifstream file(portFile, std::ios::binary);
    char buffer[32];
    file.read(buffer, sizeof(buffer));
    if (!file.eof() || file.bad()) {
        return std::nullopt;
    }

    std::string_view value(buffer, static_cast<std::size_t>(file.gcount()));
    if (value.substr(0, 3) == "\xEF\xBB\xBF") {
        value.remove_prefix(3);
    }

    constexpr std::string_view Whitespace = " \t\r\n";
    const auto first = value.find_first_not_of(Whitespace);
    if (first == std::string_view::npos) {
        return std::nullopt;
    }
    value = value.substr(first, value.find_last_not_of(Whitespace) - first + 1);

    unsigned int port = 0;
    const char* end = value.data() + value.size();
    const auto result = std::from_chars(value.data(), end, port);
    if (result.ec == std::errc{} && result.ptr == end && port > 0 && port <= 65535) {
        return static_cast<std::uint16_t>(port);
    }
    return std::nullopt;
}

std::uint16_t ReadDSXPort(const wchar_t* legacyPortFile) noexcept
{
    try {
        if (const auto port = ReadPortFile(legacyPortFile)) {
            return *port;
        }

        const DWORD capacity = GetEnvironmentVariableW(L"LOCALAPPDATA", nullptr, 0);
        if (capacity == 0) {
            return DefaultPort;
        }

        std::wstring localAppData(capacity, L'\0');
        const DWORD length = GetEnvironmentVariableW(L"LOCALAPPDATA", localAppData.data(), capacity);
        if (length == 0 || length >= capacity) {
            return DefaultPort;
        }
        localAppData.resize(length);

        const auto steamPortFile = std::filesystem::path(localAppData) / L"DSX" / L"DSX_UDP_PortNumber.txt";
        return ReadPortFile(steamPortFile).value_or(DefaultPort);
    } catch (const std::exception&) {
        return DefaultPort;
    }
}

class UdpSocket {
public:
    UdpSocket() noexcept
    {
        WSADATA data{};
        winsockStarted_ = WSAStartup(MAKEWORD(2, 2), &data) == 0;
        if (!winsockStarted_) {
            return;
        }

        socket_ = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (socket_ == INVALID_SOCKET) {
            return;
        }

        u_long nonBlocking = 1;
        if (ioctlsocket(socket_, FIONBIO, &nonBlocking) == SOCKET_ERROR) {
            closesocket(socket_);
            socket_ = INVALID_SOCKET;
        }
    }

    ~UdpSocket()
    {
        if (socket_ != INVALID_SOCKET) {
            closesocket(socket_);
        }
        if (winsockStarted_) {
            WSACleanup();
        }
    }

    UdpSocket(const UdpSocket&) = delete;
    UdpSocket& operator=(const UdpSocket&) = delete;

    bool Send(const char* payload, int length, std::uint16_t port) const noexcept
    {
        if (socket_ == INVALID_SOCKET) {
            return false;
        }

        sockaddr_in destination{};
        destination.sin_family = AF_INET;
        destination.sin_port = htons(port);
        destination.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        return sendto(socket_, payload, length, 0,
                      reinterpret_cast<const sockaddr*>(&destination), sizeof(destination)) == length;
    }

private:
    bool winsockStarted_ = false;
    SOCKET socket_ = INVALID_SOCKET;
};

} // namespace

// Call outside the game thread. The socket send is nonblocking, and setup may read the port file.
extern "C" __declspec(dllexport) bool SendDSXCommand(const char* jsonPayload)
{
    const std::size_t length = strnlen_s(jsonPayload, MaxUdpPayload + 1);
    if (length == 0 || length > MaxUdpPayload) {
        return false;
    }

    // Keep the destination consistent for the effect and its delayed reset.
    static const std::uint16_t port = ReadDSXPort(LR"(C:\Temp\DualSenseX\DualSenseX_PortNumber.txt)");
    return UdpSocket{}.Send(jsonPayload, static_cast<int>(length), port);
}

// These callbacks use the Lua C calling convention and return zero Lua values.
// They never access lua_State, so the DLL needs no Lua runtime or UE4SS SDK.
struct lua_State;

namespace {

int SendLuaPacket(const char* payload)
{
    if (!SendDSXCommand(payload)) {
        OutputDebugStringA("[Subnautica2DualSense] Failed to send a DualSenseX trigger update.\n");
    }
    return 0;
}

int SendVibration(int side, int intensity)
{
    if (intensity <= 0) {
        return SendLuaPacket(side == 1 ? LeftNormalPacket : NormalPacket);
    }
    char packet[96];
    std::snprintf(packet, sizeof(packet), R"({"instructions":[{"type":1,"parameters":[0,%d,8,%d]}]})", side, intensity);
    return SendLuaPacket(packet);
}

int SendToolResistance(double scale)
{
    const int force = static_cast<int>(std::lround(6 * Slider("tools_trigger_intensity") * scale));
    if (force <= 0) {
        return SendLuaPacket(NormalPacket);
    }
    char packet[96];
    std::snprintf(packet, sizeof(packet), R"({"instructions":[{"type":1,"parameters":[0,2,13,%d,%d]}]})",
        scale > 1 ? 2 : 3, std::min(force, 8));
    return SendLuaPacket(packet);
}

int SendImpactKick()
{
    const auto force = static_cast<int>(Slider("impact_trigger_force"));
    if (!force) {
        return 0;
    }
    // Both triggers enter Resistance in the same datagram. Zone 1 puts the kick near the start of travel.
    char packet[128];
    std::snprintf(packet, sizeof(packet),
        R"({"instructions":[{"type":1,"parameters":[0,1,13,1,%d]},{"type":1,"parameters":[0,2,13,1,%d]}]})",
        force, force);
    return SendLuaPacket(packet);
}

constexpr wchar_t SettingsClass[] = L"Subnautica2DualSenseSettings";
constexpr UINT ShowSettingsMessage = WM_APP + 1;
enum SettingsId { EnglishButton = 1000, RussianButton, PresetCombo, ApplyButton, ImportButton, ExportButton, ParameterBase = 2000 };
std::atomic<HWND> settingsWindow = nullptr;
std::atomic<bool> settingsRunning = false;
std::atomic<bool> settingsClosing = false;
std::atomic<bool> settingsApplied = false;
std::atomic<ULONGLONG> lastSettingsToggle = 0;

void ToggleSettings();

void ShowSettingsForeground(HWND window)
{
    if (IsIconic(window)) {
        ShowWindow(window, SW_RESTORE);
    } else if (!IsWindowVisible(window)) {
        ShowWindow(window, SW_SHOWNORMAL);
    }

    SetWindowPos(window, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
    BringWindowToTop(window);
    if (SetForegroundWindow(window)) {
        return;
    }

    DWORD foregroundProcess = 0;
    const DWORD foregroundThread = GetWindowThreadProcessId(GetForegroundWindow(), &foregroundProcess);
    const DWORD settingsThread = GetCurrentThreadId();
    if (foregroundProcess == GetCurrentProcessId() && foregroundThread != settingsThread
        && AttachThreadInput(settingsThread, foregroundThread, TRUE)) {
        SetForegroundWindow(window);
        AttachThreadInput(settingsThread, foregroundThread, FALSE);
    }
}

std::wstring Wide(const std::string& utf8)
{
    const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    if (size <= 0) {
        return {};
    }
    std::wstring result(size, L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), static_cast<int>(utf8.size()), result.data(), size);
    return result;
}

std::wstring ButtonCaption(std::wstring text)
{
    for (std::size_t next = 0; (next = text.find(L'&', next)) != std::wstring::npos; next += 2) {
        text.insert(next, 1, L'&');
    }
    return text;
}

class SettingsPanel {
public:
    SettingsPanel(HMODULE module, profiles::fs::path root, profiles::Schema schema)
        : module_(module), root_(std::move(root)), schema_(std::move(schema))
    {
        draft_ = profiles::Normalize(schema_, profiles::ReadObject(ConfigPath()).value_or(profiles::Values{}));
    }

    void Run()
    {
        WNDCLASSW cls{};
        cls.lpfnWndProc = WindowProc;
        cls.hInstance = module_;
        cls.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        cls.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
        cls.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
        cls.lpszClassName = SettingsClass;
        if (!RegisterClassW(&cls)) {
            return;
        }
        RECT area{};
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &area, 0);
        const int width = std::min(780L, area.right - area.left);
        const int height = std::min(790L, area.bottom - area.top);
        const auto title = Text("title");
        HWND window = CreateWindowExW(WS_EX_CONTROLPARENT | WS_EX_TOPMOST, SettingsClass, title.c_str(),
            WS_OVERLAPPEDWINDOW & ~WS_MINIMIZEBOX,
            area.left + (area.right - area.left - width) / 2, area.top + (area.bottom - area.top - height) / 2,
            width, height, nullptr, nullptr, module_, this);
        if (window) {
            if (settingsClosing.load()) {
                DestroyWindow(window);
            } else {
                ShowSettingsForeground(window);
                settingsWindow.store(window);
                if (settingsClosing.load()) {
                    PostMessageW(window, WM_CLOSE, 0, 0);
                }
                MSG message;
                while (GetMessageW(&message, nullptr, 0, 0) > 0) {
                    if (message.message == WM_KEYDOWN && message.wParam == VK_F2
                        && (GetKeyState(VK_CONTROL) & 0x8000)) {
                        if ((message.lParam & (1L << 30)) == 0) {
                            ToggleSettings();
                        }
                        continue;
                    }
                    if (!IsDialogMessageW(window, &message)) {
                        TranslateMessage(&message);
                        DispatchMessageW(&message);
                    }
                }
                if (IsWindow(window)) {
                    DestroyWindow(window);
                }
            }
        }
        UnregisterClassW(SettingsClass, module_);
        if (font_) {
            DeleteObject(font_);
        }
    }

private:
    struct Row {
        HWND label = nullptr;
        HWND control = nullptr;
        HWND value = nullptr;
    };

    profiles::fs::path ConfigPath() const { return root_ / L"config.json"; }
    const std::string& Language() const { return draft_.at("language").get<std::string>(); }
    std::wstring Localize(const profiles::Label& label) const { return Wide(Language() == "ru" ? label.ru : label.en); }
    std::wstring Text(const char* key) const
    {
        const auto found = schema_.strings.find(key);
        return found == schema_.strings.end() ? Wide(key) : Localize(found->second);
    }
    int Px(int units) const { return MulDiv(units, dpi_, 96); }

    HWND Control(HWND parent, LPCWSTR cls, DWORD style, int id = 0, DWORD extended = 0)
    {
        HWND control = CreateWindowExW(extended, cls, L"", WS_CHILD | WS_VISIBLE | style, 0, 0, 0, 0,
            parent, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), module_, nullptr);
        if (!control) {
            throw std::runtime_error("Could not create settings control");
        }
        SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(font_), FALSE);
        return control;
    }

    void CreateControls()
    {
        dpi_ = GetDpiForWindow(window_);
        font_ = CreateFontW(-Px(15), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
        language_ = Control(window_, L"STATIC", SS_CENTERIMAGE);
        en_ = Control(window_, L"BUTTON", BS_AUTORADIOBUTTON | WS_TABSTOP | WS_GROUP, EnglishButton);
        ru_ = Control(window_, L"BUTTON", BS_AUTORADIOBUTTON | WS_TABSTOP, RussianButton);
        presetLabel_ = Control(window_, L"STATIC", SS_CENTERIMAGE | WS_GROUP);
        preset_ = Control(window_, L"COMBOBOX", CBS_DROPDOWNLIST | WS_TABSTOP | WS_VSCROLL, PresetCombo);
        viewport_ = Control(window_, L"STATIC", WS_CLIPCHILDREN | WS_VSCROLL, 0, WS_EX_CONTROLPARENT);
        SetWindowSubclass(viewport_, ViewportProc, 1, reinterpret_cast<DWORD_PTR>(this));
        for (const auto& parameter : schema_.parameters) {
            Row row;
            const int id = ParameterBase + static_cast<int>(rows_.size());
            if (parameter.toggle) {
                row.control = Control(viewport_, L"BUTTON", BS_AUTOCHECKBOX | WS_TABSTOP, id);
            } else {
                row.label = Control(viewport_, L"STATIC", SS_LEFT);
                row.control = Control(viewport_, TRACKBAR_CLASSW, TBS_NOTICKS | WS_TABSTOP, id);
                row.value = Control(viewport_, L"STATIC", SS_RIGHT | SS_CENTERIMAGE);
                SendMessageW(row.control, TBM_SETRANGEMAX, FALSE, std::lround((parameter.max - parameter.min) / parameter.step));
            }
            rows_.push_back(row);
        }
        apply_ = Control(window_, L"BUTTON", BS_DEFPUSHBUTTON | WS_TABSTOP, ApplyButton);
        import_ = Control(window_, L"BUTTON", BS_PUSHBUTTON | WS_TABSTOP, ImportButton);
        export_ = Control(window_, L"BUTTON", BS_PUSHBUTTON | WS_TABSTOP, ExportButton);
        status_ = Control(window_, L"STATIC", SS_LEFT);
        Translate();
        UpdateControls();
        Layout();
    }

    void Translate()
    {
        SetWindowTextW(window_, Text("title").c_str());
        SetWindowTextW(language_, Text("language").c_str());
        SetWindowTextW(en_, Text("en").c_str());
        SetWindowTextW(ru_, Text("ru").c_str());
        SetWindowTextW(presetLabel_, Text("preset").c_str());
        SetWindowTextW(apply_, Text("apply").c_str());
        SetWindowTextW(import_, Text("import").c_str());
        SetWindowTextW(export_, Text("export").c_str());
        for (std::size_t i = 0; i < rows_.size(); ++i) {
            const auto label = Localize(schema_.parameters[i].label);
            if (rows_[i].label) {
                SetWindowTextW(rows_[i].label, label.c_str());
            } else {
                SetWindowTextW(rows_[i].control, ButtonCaption(label).c_str());
            }
        }
        SendMessageW(en_, BM_SETCHECK, Language() == "en" ? BST_CHECKED : BST_UNCHECKED, 0);
        SendMessageW(ru_, BM_SETCHECK, Language() == "ru" ? BST_CHECKED : BST_UNCHECKED, 0);
        SendMessageW(preset_, CB_RESETCONTENT, 0, 0);
        const auto custom = Text("custom");
        SendMessageW(preset_, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(custom.c_str()));
        for (const auto& item : schema_.presets) {
            const auto caption = Localize(item.label);
            SendMessageW(preset_, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(caption.c_str()));
        }
        SendMessageW(preset_, CB_SETCURSEL, selectedPreset_, 0);
        ShowStatus(statusKey_);
    }

    void Layout()
    {
        RECT client{};
        GetClientRect(window_, &client);
        const int width = client.right;
        const int height = client.bottom;
        const int gap = Px(16);
        MoveWindow(language_, gap, Px(14), Px(94), Px(25), TRUE);
        MoveWindow(en_, Px(108), Px(14), Px(58), Px(25), TRUE);
        MoveWindow(ru_, Px(169), Px(14), Px(58), Px(25), TRUE);
        MoveWindow(presetLabel_, gap, Px(49), Px(137), Px(24), TRUE);
        MoveWindow(preset_, Px(152), Px(49), std::min(Px(360), width - Px(169)), Px(220), TRUE);
        MoveWindow(viewport_, gap, Px(88), width - 2 * gap, std::max(0, height - Px(164)), TRUE);
        const int buttonsY = height - Px(62);
        MoveWindow(apply_, gap, buttonsY, Px(168), Px(30), TRUE);
        MoveWindow(import_, Px(192), buttonsY, Px(153), Px(30), TRUE);
        MoveWindow(export_, Px(353), buttonsY, Px(153), Px(30), TRUE);
        MoveWindow(status_, gap, height - Px(25), width - 2 * gap, Px(23), TRUE);
        RECT area{};
        GetClientRect(viewport_, &area);
        SCROLLINFO info{sizeof(info), SIF_RANGE | SIF_PAGE, 0, std::max(0, static_cast<int>(rows_.size()) * Px(40) - 1),
            static_cast<UINT>(std::max(0L, area.bottom))};
        SetScrollInfo(viewport_, SB_VERT, &info, TRUE);
        LayoutRows();
    }

    void LayoutRows()
    {
        RECT area{};
        GetClientRect(viewport_, &area);
        const int width = area.right;
        const int labelWidth = width * 54 / 100;
        const int offset = GetScrollPos(viewport_, SB_VERT);
        for (std::size_t i = 0; i < rows_.size(); ++i) {
            const int y = static_cast<int>(i) * Px(40) - offset;
            const auto& row = rows_[i];
            if (row.label) {
                MoveWindow(row.label, Px(3), y + Px(7), labelWidth - Px(8), Px(33), TRUE);
                MoveWindow(row.control, labelWidth, y + Px(4), std::max(1, width - labelWidth - Px(58)), Px(30), TRUE);
                MoveWindow(row.value, width - Px(54), y, Px(47), Px(35), TRUE);
            } else {
                MoveWindow(row.control, Px(3), y, width - Px(10), Px(35), TRUE);
            }
        }
    }

    void Scroll(int code, int wheel = 0)
    {
        SCROLLINFO info{sizeof(info), SIF_ALL};
        GetScrollInfo(viewport_, SB_VERT, &info);
        int position = info.nPos;
        switch (code) {
        case SB_LINEUP: position -= Px(40); break;
        case SB_LINEDOWN: position += Px(40); break;
        case SB_PAGEUP: position -= static_cast<int>(info.nPage); break;
        case SB_PAGEDOWN: position += static_cast<int>(info.nPage); break;
        case SB_THUMBTRACK:
        case SB_THUMBPOSITION: position = info.nTrackPos; break;
        case SB_TOP: position = 0; break;
        case SB_BOTTOM: position = info.nMax; break;
        default: position -= wheel * Px(120) / WHEEL_DELTA; break;
        }
        SetScrollPos(viewport_, SB_VERT, position, TRUE);
        LayoutRows();
    }

    void RefreshValue(std::size_t i)
    {
        wchar_t value[32];
        std::swprintf(value, std::size(value), L"%.3G", draft_.at(schema_.parameters[i].key).get<double>());
        SetWindowTextW(rows_[i].value, value);
    }

    void UpdateControls()
    {
        for (std::size_t i = 0; i < rows_.size(); ++i) {
            const auto& parameter = schema_.parameters[i];
            const auto& value = draft_.at(parameter.key);
            if (parameter.toggle) {
                SendMessageW(rows_[i].control, BM_SETCHECK, value.get<bool>() ? BST_CHECKED : BST_UNCHECKED, 0);
            } else {
                SendMessageW(rows_[i].control, TBM_SETPOS, TRUE, std::lround((value.get<double>() - parameter.min) / parameter.step));
                RefreshValue(i);
            }
        }
    }

    void UpdateDraft(HWND control)
    {
        if (!control) {
            return;
        }
        const int index = GetDlgCtrlID(control) - ParameterBase;
        if (index < 0 || static_cast<std::size_t>(index) >= rows_.size()) {
            return;
        }
        const auto& parameter = schema_.parameters[index];
        if (parameter.toggle) {
            draft_[parameter.key] = picojson::value(SendMessageW(control, BM_GETCHECK, 0, 0) == BST_CHECKED);
        } else {
            const auto ticks = static_cast<double>(SendMessageW(control, TBM_GETPOS, 0, 0));
            draft_[parameter.key] = picojson::value(std::min(parameter.max, parameter.min + ticks * parameter.step));
            RefreshValue(index);
        }
        selectedPreset_ = 0;
        SendMessageW(preset_, CB_SETCURSEL, 0, 0);
        ShowStatus("ready");
    }

    void ShowStatus(const char* key)
    {
        statusKey_ = key;
        SetWindowTextW(status_, Text(key).c_str());
    }

    void Apply()
    {
        if (profiles::WriteObject(ConfigPath(), profiles::Normalize(schema_, draft_))) {
            settingsApplied.store(true);
            ShowStatus("applied");
        } else {
            ShowStatus("write_error");
        }
    }

    void ChangeLanguage(const char* language)
    {
        draft_["language"] = picojson::value(language);
        auto saved = profiles::Normalize(schema_, profiles::ReadObject(ConfigPath()).value_or(profiles::Values{}), language);
        saved["language"] = picojson::value(language);
        Translate();
        if (!profiles::WriteObject(ConfigPath(), saved)) {
            ShowStatus("write_error");
        }
    }

    void LoadProfile(const profiles::fs::path& path, bool keepLanguage)
    {
        const auto raw = profiles::ReadObject(path);
        if (!raw) {
            ShowStatus("read_error");
            SendMessageW(preset_, CB_SETCURSEL, 0, 0);
            selectedPreset_ = 0;
            return;
        }
        const std::string language = Language();
        draft_ = profiles::Normalize(schema_, *raw, language);
        if (keepLanguage) {
            draft_["language"] = picojson::value(language);
        }
        Translate();
        UpdateControls();
        ShowStatus("imported");
    }

    void FileDialog(bool save)
    {
        std::wstring name(32768, L'\0');
        std::wstring filter = Text("json_files");
        filter.push_back(L'\0');
        filter.append(L"*.json");
        filter.push_back(L'\0');
        const auto title = Text(save ? "export" : "import");
        OPENFILENAMEW dialog{};
        dialog.lStructSize = sizeof(dialog);
        dialog.hwndOwner = window_;
        dialog.lpstrFilter = filter.c_str();
        dialog.lpstrFile = name.data();
        dialog.nMaxFile = static_cast<DWORD>(name.size());
        dialog.lpstrTitle = title.c_str();
        dialog.lpstrDefExt = L"json";
        dialog.Flags = OFN_EXPLORER | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR
            | (save ? OFN_OVERWRITEPROMPT : OFN_FILEMUSTEXIST);
        const BOOL accepted = save ? GetSaveFileNameW(&dialog) : GetOpenFileNameW(&dialog);
        if (!accepted) {
            if (CommDlgExtendedError()) {
                ShowStatus("dialog_error");
            }
            return;
        }
        const profiles::fs::path path(name.c_str());
        if (save) {
            ShowStatus(profiles::WriteObject(path, profiles::Normalize(schema_, draft_)) ? "exported" : "write_error");
        } else {
            selectedPreset_ = 0;
            LoadProfile(path, false);
        }
    }

    void Command(int id, int notification, HWND control)
    {
        if (id == PresetCombo && notification == CBN_SELCHANGE) {
            const auto index = SendMessageW(preset_, CB_GETCURSEL, 0, 0);
            selectedPreset_ = index > 0 ? static_cast<int>(index) : 0;
            if (selectedPreset_) {
                LoadProfile(root_ / L"profiles" / schema_.presets.at(selectedPreset_ - 1).file, true);
            }
        } else if (notification == BN_CLICKED) {
            switch (id) {
            case EnglishButton: ChangeLanguage("en"); break;
            case RussianButton: ChangeLanguage("ru"); break;
            case ApplyButton: Apply(); break;
            case IDCANCEL: DestroyWindow(window_); break;
            case ImportButton: FileDialog(false); break;
            case ExportButton: FileDialog(true); break;
            default: UpdateDraft(control); break;
            }
        }
    }

    static LRESULT CALLBACK ViewportProc(HWND window, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR data)
    {
        auto& self = *reinterpret_cast<SettingsPanel*>(data);
        try {
            switch (message) {
            case WM_VSCROLL: self.Scroll(LOWORD(wParam)); return 0;
            case WM_MOUSEWHEEL: self.Scroll(-1, GET_WHEEL_DELTA_WPARAM(wParam)); return 0;
            case WM_HSCROLL: self.UpdateDraft(reinterpret_cast<HWND>(lParam)); return 0;
            case WM_COMMAND: self.Command(LOWORD(wParam), HIWORD(wParam), reinterpret_cast<HWND>(lParam)); return 0;
            }
        } catch (const std::exception&) {
            self.ShowStatus("read_error");
            return 0;
        }
        return DefSubclassProc(window, message, wParam, lParam);
    }

    static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wParam, LPARAM lParam)
    {
        if (message == WM_NCCREATE) {
            auto* self = static_cast<SettingsPanel*>(reinterpret_cast<CREATESTRUCTW*>(lParam)->lpCreateParams);
            self->window_ = window;
            SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
        }
        auto* self = reinterpret_cast<SettingsPanel*>(GetWindowLongPtrW(window, GWLP_USERDATA));
        if (!self) {
            return DefWindowProcW(window, message, wParam, lParam);
        }
        try {
            switch (message) {
            case WM_CREATE: self->CreateControls(); return 0;
            case WM_GETMINMAXINFO: {
                auto& info = *reinterpret_cast<MINMAXINFO*>(lParam);
                info.ptMinTrackSize = {self->Px(555), self->Px(330)};
                return 0;
            }
            case WM_SIZE: if (self->status_) { self->Layout(); } return 0;
            case DM_GETDEFID: return MAKELONG(ApplyButton, DC_HASDEFID);
            case WM_MOUSEWHEEL: self->Scroll(-1, GET_WHEEL_DELTA_WPARAM(wParam)); return 0;
            case WM_COMMAND: self->Command(LOWORD(wParam), HIWORD(wParam), reinterpret_cast<HWND>(lParam)); return 0;
            case ShowSettingsMessage:
                if (!settingsClosing.load()) {
                    ShowSettingsForeground(window);
                }
                return 0;
            case WM_DESTROY:
                settingsClosing.store(true);
                settingsWindow.store(nullptr);
                PostQuitMessage(0);
                return 0;
            }
        } catch (const std::exception&) {
            if (message == WM_CREATE) {
                return -1;
            }
            self->ShowStatus("read_error");
            return 0;
        }
        return DefWindowProcW(window, message, wParam, lParam);
    }

    HMODULE module_;
    profiles::fs::path root_;
    profiles::Schema schema_;
    profiles::Values draft_;
    std::vector<Row> rows_;
    int selectedPreset_ = 0;
    const char* statusKey_ = "ready";
    int dpi_ = 96;
    HFONT font_ = nullptr;
    HWND window_ = nullptr;
    HWND language_ = nullptr, en_ = nullptr, ru_ = nullptr;
    HWND presetLabel_ = nullptr, preset_ = nullptr, viewport_ = nullptr;
    HWND apply_ = nullptr, import_ = nullptr, export_ = nullptr, status_ = nullptr;
};

DWORD WINAPI SettingsThread(void* parameter)
{
    const auto module = static_cast<HMODULE>(parameter);
    try {
        const INITCOMMONCONTROLSEX controls{sizeof(controls), ICC_BAR_CLASSES};
        InitCommonControlsEx(&controls);
        auto root = ModDirectory(module);
        if (!root.empty()) {
            if (auto schema = profiles::ReadSchema(root / L"schema.json")) {
                SettingsPanel(module, std::move(root), std::move(*schema)).Run();
            } else {
                MessageBoxW(nullptr, L"Unable to read schema.json / Не удалось прочитать schema.json.",
                    L"Subnautica 2 DualSense", MB_OK | MB_ICONERROR);
            }
        }
    } catch (const std::exception&) {
        OutputDebugStringW(L"[Subnautica2DualSense] Settings thread failed.\n");
    }
    settingsRunning.store(false);
    FreeLibraryAndExitThread(module, 0);
}

void OpenSettings()
{
    if (const HWND window = settingsWindow.load()) {
        if (!settingsClosing.load()) {
            PostMessageW(window, ShowSettingsMessage, 0, 0);
        }
        return;
    }
    if (settingsRunning.exchange(true)) {
        return;
    }

    settingsClosing.store(false);
    const auto module = BridgeModule(0);
    if (const HANDLE thread = module ? CreateThread(nullptr, 0, SettingsThread, module, 0, nullptr) : nullptr) {
        CloseHandle(thread);
    } else {
        if (module) {
            FreeLibrary(module);
        }
        settingsRunning.store(false);
        OutputDebugStringW(L"[Subnautica2DualSense] Could not start settings thread.\n");
    }
}

void CloseSettings()
{
    settingsClosing.store(true);
    if (const HWND window = settingsWindow.load()) {
        PostMessageW(window, WM_CLOSE, 0, 0);
    }
}

void ToggleSettings()
{
    // Both UE4SS and the focused settings panel can receive the same shortcut.
    const ULONGLONG now = GetTickCount64();
    auto last = lastSettingsToggle.load();
    do {
        if (last && (now <= last || now - last < 120)) {
            return;
        }
    } while (!lastSettingsToggle.compare_exchange_weak(last, now));

    if (settingsRunning.load() && !settingsClosing.load()) {
        CloseSettings();
    } else {
        OpenSettings();
    }
}

} // namespace

extern "C" __declspec(dllexport) int SendDSXResistanceLua(lua_State*)
{
    return SendToolResistance(1);
}

extern "C" __declspec(dllexport) int SendDSXDebugResistanceLua(lua_State*)
{
    return SendLuaPacket(R"({"instructions":[{"type":1,"parameters":[0,2,13,3,3]}]})");
}

extern "C" __declspec(dllexport) int ClearDSXTriggerLua(lua_State*)
{
    return SendLuaPacket(NormalPacket);
}

extern "C" __declspec(dllexport) int SendDSXLeftResistanceLua(lua_State*)
{
    return SendLuaPacket(LeftResistancePacket);
}

extern "C" __declspec(dllexport) int ClearDSXLeftTriggerLua(lua_State*)
{
    return SendLuaPacket(LeftNormalPacket);
}

extern "C" __declspec(dllexport) int SendDSXAbilityVibrationLua(lua_State*)
{
    return SendVibration(2, static_cast<int>(std::lround(36 * Slider("tools_trigger_intensity"))));
}

extern "C" __declspec(dllexport) int SendDSXInteractionPulseLua(lua_State*)
{
    return SendVibration(2, static_cast<int>(std::lround(60 * Slider("tools_trigger_intensity"))));
}

extern "C" __declspec(dllexport) int SendDSXDamagePulseLua(lua_State*)
{
    return SendLuaPacket(DamagePulsePacket);
}

extern "C" __declspec(dllexport) int SendDSXGasDetentLua(lua_State*)
{
    return SendLuaPacket(GasDetentPacket);
}

extern "C" __declspec(dllexport) int SendDSXImpactKickLua(lua_State*)
{
    return SendImpactKick();
}

extern "C" __declspec(dllexport) int SendDSXBoostVibrationLua(lua_State*)
{
    return SendLuaPacket(BoostPacket);
}

extern "C" __declspec(dllexport) int SendDSXRoarLeftLua(lua_State*)
{
    return SendLuaPacket(RoarLeftPacket);
}

extern "C" __declspec(dllexport) int SendDSXRoarRightLua(lua_State*)
{
    return SendLuaPacket(RoarRightPacket);
}

extern "C" __declspec(dllexport) int SendDSXMeleeResistanceLua(lua_State*)
{
    return SendToolResistance(7.0 / 3.0);
}

extern "C" __declspec(dllexport) int SendDSXEngineHumLua(lua_State*)
{
    return SendLuaPacket(EngineHumPacket);
}

extern "C" __declspec(dllexport) int SendDSXEngineHumFastLua(lua_State*)
{
    return SendLuaPacket(EngineHumFastPacket);
}

extern "C" __declspec(dllexport) int SendDSXDialogueLeftLua(lua_State*)
{
    return SendVibration(1, static_cast<int>(std::lround(24 * Slider("dialogue_pulse"))));
}

extern "C" __declspec(dllexport) int SendDSXDialogueRightLua(lua_State*)
{
    return SendVibration(2, static_cast<int>(std::lround(24 * Slider("dialogue_pulse"))));
}

extern "C" __declspec(dllexport) int ClearDSXTriggersLua(lua_State*)
{
    return SendLuaPacket(ClearBothPacket);
}

extern "C" __declspec(dllexport) int ReloadDSXSettingsLua(lua_State*)
{
    try {
        if (ReloadEffectSettings()) {
            return 0;
        }
    } catch (const std::exception&) {
    }
    OutputDebugStringW(L"[Subnautica2DualSense] Could not reload trigger settings.\n");
    return 0;
}

extern "C" __declspec(dllexport) int ConsumeDSXSettingsApplyLua(lua_State*)
{
    // The Lua caller supplies true. Return that argument as the result only when Apply ran.
    return settingsApplied.exchange(false) ? 1 : 0;
}

extern "C" __declspec(dllexport) int OpenDSXSettingsLua(lua_State*)
{
    OpenSettings();
    return 0;
}

extern "C" __declspec(dllexport) int ToggleDSXSettingsLua(lua_State*)
{
    ToggleSettings();
    return 0;
}

extern "C" __declspec(dllexport) bool IsSettingsWindowOpen()
{
    return settingsWindow.load() != nullptr;
}

extern "C" __declspec(dllexport) int IsSettingsWindowOpenLua(lua_State*)
{
    // Return the true argument supplied by Lua only while the panel exists.
    return !settingsClosing.load() && IsSettingsWindowOpen() ? 1 : 0;
}

extern "C" __declspec(dllexport) int CloseDSXSettingsLua(lua_State*)
{
    CloseSettings();
    return 0;
}

BOOL WINAPI DllMain(HINSTANCE, DWORD, LPVOID)
{
    // Winsock startup and cleanup run outside the Windows loader lock.
    return TRUE;
}
