# fvpn — FortiGate SSL VPN trên command line (macOS)

FortiClient bản macOS **không có** lệnh CLI để kết nối tunnel (`epctrl` chỉ đăng ký EMS,
`fcconfig` chỉ import/export profile). Thư mục này dùng `openfortivpn` để đưa đúng cái SSL
VPN đó ra shell — nên dùng được trong script, trong Hammerspoon, hay nhờ một assistant bật hộ.

Các lệnh:

| lệnh | việc nó làm |
| --- | --- |
| `fvpn up <gateway> [giây]` | kết nối, chờ approve trên FortiToken (mặc định 30s) |
| `fvpn down [gateway]` | ngắt (không cần tên — chỉ có một tunnel) |
| `fvpn manual <gateway>` | dự phòng tương tác: tự gõ mật khẩu + OTP trong terminal |
| `fvpn status` | `connected ip=…` / `routes -> ppp0: …` / `default -> en0` / `split dns: 4/4 …`, hoặc `disconnected` |
| `fvpn list` | liệt kê gateway đã cài, đánh dấu cái đang kết nối |
| `fvpn logs <gateway> [dòng]` | xem `/var/log/fvpn-<gateway>.log` |

Thuộc tính bảo mật, mô hình mối đe doạ và rủi ro chấp nhận: xem [SECURITY.md](SECURITY.md).

Hai phần phụ (không bắt buộc):

* `fvpn-watch.sh` + `ai.fvpn.watch.plist` — launchd agent bắn notification macOS khi
  tunnel rớt hoặc không lên được.
* dòng VPN trong alert `opt+T` của Hammerspoon (xem `../.hammerspoon/private/config.lua`).

## Yêu cầu

* macOS 13+, Homebrew.
* `brew install openfortivpn`.
* Mật khẩu tài khoản VPN, và FortiToken Mobile (approve push) hoặc mã OTP.
* Không bắt buộc: FortiClient đã có profile VPN — script setup đọc để tự dò danh sách gateway.

## Cài đặt

```bash
brew install openfortivpn

git clone git@github.com:tibuchivn/fvpn.git ~/tung/fvpn
cd ~/tung/fvpn
cp fvpn.local.example.sh fvpn.local.sh      # rồi sửa: VPN_USER, GATEWAY_DOMAIN, ...
$EDITOR fvpn.local.sh                       # đã gitignore, không commit

bash fvpn-setup.sh
```

`fvpn-setup.sh` hỏi mật khẩu macOS một lần, sau đó:

1. lưu mật khẩu VPN vào **login keychain** (item theo `KEYCHAIN_ITEM`);
2. dò gateway từ `vpn.plist` của FortiClient (profile SSL có server dạng
   `<GATEWAY_PREFIX><tên>.<GATEWAY_DOMAIN>`), hoặc dùng `FVPN_GATEWAYS` trong
   `fvpn.local.sh`;
3. kiểm chứng cert của từng gateway (platform trust + đúng hostname) rồi pin SHA-256;
4. cài **bản copy root-owned** của `openfortivpn` + các dylib vào `/usr/local/libexec/fvpn/`,
   và stub pinentry `/usr/local/libexec/fvpn-pinentry`;
5. ghi `/usr/local/etc/openfortivpn/<gateway>.conf` (mode 600, **không có mật khẩu**);
6. cài `/usr/local/sbin/fvpn-root` (helper chạy root) và `/usr/local/bin/fvpn` (wrapper
   cho user), kèm đúng một dòng `NOPASSWD` trong sudoers cho helper đó;
7. tự kiểm tra: binary pinned chạy được bằng root, stub trả lời đúng hội thoại pinentry
   lấy từ keychain.

Chạy lại bất cứ lúc nào: nó giữ nguyên item keychain (dùng `--reset-cred` nếu muốn thay
mật khẩu) và làm mới config, pin, binary.

### Không bắt buộc: notification khi rớt

```bash
mkdir -p ~/bin
ln -sf ~/tung/fvpn/fvpn-watch.sh ~/bin/fvpn-watch.sh
cp ai.fvpn.watch.plist ~/Library/LaunchAgents/
# sửa đường dẫn trong plist nếu home khác
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/ai.fvpn.watch.plist
launchctl print gui/$(id -u)/ai.fvpn.watch | grep -E 'state|runs|run interval'
```

Notification hiện dưới tên **Script Editor**; bật trong System Settings → Notifications.
Mỗi request tối đa một banner, và chỉ khi tunnel **đã lên rồi mất**:
- im lặng trong lúc FortiToken còn rung chờ approve — request có kèm deadline
  (`up <gw> <epoch> <deadline>`, thường là timeout của `fvpn up` + 15s);
- im lặng với `fvpn up` mà tunnel không lên: `fvpn up` đã in lỗi ra terminal và không mất
  gì cả. Muốn báo cả trường hợp này thì đặt `UP_FAIL_NOTIFY=1` trong `fvpn.local.sh`;
- im lặng sau `fvpn down`, và khi vừa đăng nhập máy mà chưa yêu cầu VPN.

Không cần "ack" gì cả: request kết thúc là watcher tự im, nên không phải chạy `fvpn down`
chỉ để tắt thông báo.

Tunnel còn "up" nhưng không đi được packet nào thì xử lý riêng: khi `ppp0` vẫn tồn tại mà
không địa chỉ `DNS_PROBE` nào trả lời trong `DNS_FAIL_MAX` lần kiểm liên tiếp (mặc định 3,
tức khoảng 3 phút), watcher bắn **VPN dead** rồi tự chạy `fvpn down` — tunnel chết được gỡ
route split và các file `/etc/resolver` của nó. `DNS_PROBE` có thể liệt kê nhiều địa chỉ:
chỉ coi là chết khi **tất cả** đều không trả lời, nên một host chặn ICMP không thể kéo sập
tunnel đang tốt. Đặt `DNS_AUTODOWN=0` trong `fvpn.local.sh` nếu chỉ muốn báo mà không ngắt.

## Split tunnel

Chỉ các dải mạng nội bộ đi qua VPN; mọi thứ khác (default route, DNS công cộng, internet
bình thường) vẫn đi đường mạng vật lý. Giá trị nằm trong `fvpn.local.sh` và được nhúng vào
root helper lúc cài:

| biến | ý nghĩa |
| --- | --- |
| `SPLIT_ROUTES` | các CIDR đi qua `ppp0` (ví dụ `10.0.0.0/8 172.16.0.0/12` cho toàn bộ không gian nội bộ 10/8 + 172.16/12) |
| `SPLIT_DOMAINS` | tên miền phân giải bằng DNS nội bộ qua `/etc/resolver/<domain>`; subdomain cũng được phủ (`webmd.com` phủ luôn `portal.webmd.com`) |
| `SPLIT_DNS` | địa chỉ DNS nội bộ ghi vào các file resolver đó |
| `SPLIT_HOSTS` | tên phân giải qua DNS nội bộ nhưng ra địa chỉ public: resolve sau khi tunnel lên rồi thêm route `/32` qua `ppp0` |

Cách nối: config sinh ra đặt `set-routes = 0`, `set-dns = 0` và `pppd-use-peerdns = 0` để
`openfortivpn` chỉ dựng `ppp0` (bản 1.24 không có option `add-route` và gateway không đẩy
split route nào). `fvpn-root` làm phần còn lại:

* `up` thêm `SPLIT_ROUTES` bằng `route add -net <cidr> -interface ppp0`, ghi các file
  resolver (mode 644, ghi atomic), resolve từng tên trong `SPLIT_HOSTS` bằng
  `dig @<SPLIT_DNS đầu tiên>` rồi thêm route `-host` cho từng địa chỉ (lưu vào
  `/var/log/fvpn-split`), sau đó xả cache DNS. State cũ từ phiên bị crash được dọn trước.
* `down` (và `up` thất bại) xoá các route đó, các host route đã ghi, file resolver và xả
  cache DNS lần nữa.
* `manual` cài/dọn cùng state đó từ một subshell chạy nền vòng quanh `openfortivpn` tương
  tác, vì prompt mật khẩu/OTP cần terminal.
* Default route không bao giờ bị đụng tới, nên không còn chờ "default -> ppp0" nữa — vì vậy
  `status` hiện `routes -> ppp0: …` và `default -> en0`.

Kiểm sau khi `fvpn up <gateway>`:

```bash
fvpn status                            # routes -> ppp0: 10.0.0.0/8 172.16.0.0/12
netstat -rn -f inet | grep ppp0        # chỉ các route split
scutil --dns | grep -A3 webmd.com      # resolver riêng cho domain 10.10.10.20/21
curl -s https://ifconfig.me            # IP công cộng của nhà mạng, không phải gateway
```

## Sử dụng

```bash
fvpn list                  # asia1  <- connected / east2 / eu1 / west1
fvpn up asia1              # approve push trên điện thoại khi nó hiện
fvpn up asia1 90           # cho 90s để approve (15..900)
fvpn status
fvpn down                  # không cần tên gateway
fvpn manual asia1          # push không hiện: gõ mật khẩu rồi OTP
fvpn logs asia1 40
```

## Cách hoạt động và vì sao làm vậy

* **Mật khẩu không nằm trên đĩa.** Nó ở login keychain; `openfortivpn` hỏi qua
  `--pinentry=/usr/local/libexec/fvpn-pinentry` — stub Assuan trả lời yêu cầu
  `<user>_<realm>_<host>_password` từ keychain và từ chối mọi yêu cầu khác (yêu cầu token
  không bao giờ được trả bằng mật khẩu tài khoản).
* **Root chỉ chạy code root-owned.** `/opt/homebrew` do user admin sở hữu, nên chạy binary
  Homebrew bằng root qua `NOPASSWD` là một đường leo thang đặc quyền. Setup copy
  `openfortivpn` + `libssl`/`libcrypto` vào `/usr/local/libexec/fvpn`, đổi load command
  sang `@executable_path`/`@loader_path`, ký lại ad-hoc; helper từ chối mọi thứ không phải
  root-owned hoặc group/world writable — kể cả thư mục cha và file config.
* **Config được kiểm chứ không tin.** Helper còn từ chối config có `host` khác
  `<GATEWAY_PREFIX><tên>.<GATEWAY_DOMAIN>`, vì `host` bị sửa là cách gửi mật khẩu trong
  keychain sang server khác.
* **Cert được verify rồi mới pin.** Setup chứng minh platform trust (chain + hostname) và
  kiểm lại đúng cert sắp pin bằng `security verify-cert`, rồi lưu SHA-256 vào
  `trusted-cert`.
* **Không reconnect tự động.** `--persistent` gọi lại login mỗi vài giây bất kể lý do, nên
  khi mật khẩu đổi sẽ bắn liên tục và khoá tài khoản AD. Mỗi `fvpn up` chỉ một lần thử.

## Xử lý sự cố

| hiện tượng | nguyên nhân / cách sửa |
| --- | --- |
| `ERROR: Could not authenticate` | mật khẩu đã đổi (`bash fvpn-setup.sh --reset-cred`), hoặc gateway đòi token mà bạn chưa approve |
| `ERROR: no TCP connection to <host> (<ip>:443)` | đường mạng hiện tại không tới được gateway — hotspot 4G và Wi-Fi công cộng hay chặn gateway VPN. Login **chưa hề được gửi**, nên không có push nào để approve: đổi đường mạng rồi thử lại. Trước đây `up` chờ hết thời gian rồi đổ lỗi cho push |
| `ERROR: cannot resolve <host>` | DNS hoặc đường mạng hỏng; login cũng chưa được gửi |
| tunnel không lên, không thấy push | gateway có trả lời nhưng login không xong: chưa approve trong thời gian chờ, hoặc gateway chuyển sang OTP → `fvpn manual <gateway>`. Nếu openfortivpn không ghi được dòng nào, `up` giờ nói rõ điều đó thay vì in log của phiên cũ |
| `refuse: … not root-owned` / `group/world writable` | có thứ gì đã thay binary pinned hoặc config — chạy lại `fvpn-setup.sh` |
| `missing config … (re-run setup)` | gateway chưa cài: thêm profile trong FortiClient rồi chạy lại setup |
| tunnel chết đúng một ngày cố định mỗi năm | cert gateway đã renew, digest pinned không còn khớp — chạy lại setup |
| `ERROR: ppp0 already exists` | FortiClient (hoặc tunnel khác) đang bật: `fvpn down` trước |
| `previous tunnel … is still shutting down` | lần `fvpn up` trước vừa thoát và openfortivpn còn đang dọn dẹp (có thể tới ~1 phút); `up` sẽ chờ chứ không kết nối chồng lên |
| `ERROR: pid … is still there after 60s` | tiến trình đó không chịu thoát: chạy `fvpn down` (có escalate SIGKILL) rồi `fvpn up` lại |
| `fvpn up` im lặng, như không làm gì | không còn: `up` probe TCP tới gateway trước, không tới được thì thoát khác 0 kèm lý do — nếu vẫn im, xem `fvpn status` và `fvpn logs <gateway> 40` |
| host nội bộ (ví dụ RDP tới server `10.x`) timeout dù phân giải tên được | subnet của nó không nằm trong `SPLIT_ROUTES`: `route -n get <ip>` ra `en0` thay vì `ppp0`. Thêm CIDR vào `SPLIT_ROUTES` trong `fvpn.local.sh` rồi chạy lại `fvpn-setup.sh` |
| tên miền nội bộ không resolve, web ngoài vẫn bình thường | thiếu file resolver: `fvpn status` hiện `split dns: 0/4 …`; kiểm `/etc/resolver/<domain>` và `scutil --dns`. `fvpn down` rồi `fvpn up <gateway>` ghi lại các file đó |
| tên miền nội bộ treo trong khi đã ngắt VPN | file `/etc/resolver` còn sót từ phiên bị kill: chạy `fvpn down` (dù đang ngắt) để dọn; `fvpn status` in ghi chú khi thấy chúng |
| web công cộng chậm/không vào được sau `up` | bản này không đổi default route hay DNS hệ thống; kiểm client khác (FortiClient, VPN thứ hai) chiếm default route: `netstat -rn -f inet \| awk '$1=="default"'` |
| `ERROR: ppp0 came up but the split routes/DNS could not be installed` | `route` hoặc ghi `/etc/resolver` lỗi — helper đã tự tắt tunnel; xem `fvpn logs <gateway> 40` và đảm bảo root ghi được `/etc` |
| không thấy notification | bật quyền cho *Script Editor*, xem `~/Library/Logs/fvpn-watch.log` |

Log: `/var/log/fvpn-<gateway>.log` (openfortivpn), `/var/log/fvpn-pinentry.log` (nó hỏi
credential gì), `~/Library/Logs/fvpn-watch.log` (watcher).

## Bảo trì

### Thêm gateway

1. Thêm profile SSL VPN trong FortiClient, server đặt đúng dạng
   `<GATEWAY_PREFIX><tên>.<GATEWAY_DOMAIN>` (ví dụ `vpn-asia2.example.com`).
2. Chạy lại `bash fvpn-setup.sh` (hỏi mật khẩu macOS; **không** hỏi lại mật khẩu VPN
   vì keychain item đã có và được giữ nguyên). Script đọc profile từ `vpn.plist` của
   FortiClient, verify cert của gateway mới rồi ghi `/usr/local/etc/openfortivpn/<tên>.conf`.
3. Kiểm bằng `fvpn list`, rồi `fvpn up <tên>`.

Chỉ nhận profile SSL VPN (`VpnType 0`) có server khớp đúng dạng trên — profile IPsec và
hostname khác bị bỏ qua (im lặng). `FVPN_GATEWAYS` trong `fvpn.local.sh` chỉ dùng khi
không discover được gateway nào, nên không phải cách để thêm một gateway lẻ.

### Xoá gateway

Setup chỉ ghi config, không bao giờ dọn bớt, nên phải xoá file bằng tay — nếu không
`fvpn list` vẫn hiện gateway không còn tồn tại:

```bash
fvpn down
sudo rm /usr/local/etc/openfortivpn/<tên>.conf
```

### Đổi mật khẩu VPN

Mật khẩu chỉ nằm trong keychain item `fvpn-vpn-password` (không file config nào chứa),
nên chỉ cần một lệnh, không phải cài lại:

```bash
bash fvpn-setup.sh --reset-cred
```

Script hỏi mật khẩu macOS, rồi hỏi mật khẩu VPN mới hai lần (không hiện ra màn hình) và
chỉ ghi lại đúng item đó. Config, binary đã pin và rule sudoers giữ nguyên; tunnel đang
lên vẫn chạy tới khi rớt, lần `fvpn up` sau mới dùng mật khẩu mới. Nếu bỏ qua bước này,
`fvpn up` sẽ báo *Could not authenticate to gateway* — xem `fvpn logs <tên> 40` để biết
lý do (với cấu hình watcher mặc định, trường hợp này không bắn banner).

### Gateway gia hạn certificate

Mỗi config pin SHA-256 fingerprint của gateway, nên sau khi gateway đổi cert thì tunnel
không lên được. Chạy lại `bash fvpn-setup.sh`: script verify lại toàn bộ gateway (trust
của hệ thống + đúng hostname) và pin lại. Setup in cảnh báo khi cert còn hạn dưới 21 ngày
— đó là lúc nên sắp xếp chạy lại.

## Gỡ cài đặt

```bash
launchctl bootout gui/$(id -u)/ai.fvpn.watch 2>/dev/null
rm -f ~/Library/LaunchAgents/ai.fvpn.watch.plist
sudo rm -f /etc/sudoers.d/fvpn /usr/local/bin/fvpn /usr/local/sbin/fvpn-root \
           /usr/local/libexec/fvpn-pinentry /var/log/fvpn-intent /var/log/fvpn-split
sudo rm -rf /usr/local/libexec/fvpn /usr/local/etc/openfortivpn
sudo rm -f /etc/resolver/internetbrands.com /etc/resolver/webmdhealth.net \
           /etc/resolver/webmd.com /etc/resolver/webmdhelios.com   # các SPLIT_DOMAINS của bạn
security delete-generic-password -s "${KEYCHAIN_ITEM:-fvpn-vpn-password}"
```

## Giấy phép

MIT — xem [LICENSE](LICENSE).
