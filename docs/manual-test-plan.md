# Qo'lda test rejasi (P03–P10)

Bu reja loyihaning har bir talabini o'zingiz ko'rib tekshirishingiz uchun yozilgan. Har bir test uchun:
**nima tekshiriladi**, **qanday** (Swagger yoki terminal) va **nima chiqishi kerak**. Natija kutilgandek
chiqsa `[ ]` ni `[x]` qiling. VS Code'da `Ctrl+Shift+V` (Mac: `Cmd+Shift+V`) bilan ochsangiz, katakchalarni
bosib belgilash mumkin.

Kutilgan natijalar haqiqiy ishga tushirishdan olingan. Agar sizda boshqacha chiqsa, bu xato topildi degani:
qaysi test, nima chiqdi, nima kutilgan edi, shuni yozib qo'ying.

## Qanday test qilinadi

Ikki xil test bor:

- **Avtomatik testlar** (`php artisan test`, `bash check.sh`). Kompyuter o'zi tekshiradi va "passed" yoki
  "failed" deydi. Kodni o'zgartirgandan keyin har safar ishga tushiriladi.
- **Qo'lda test** (shu fayl). Siz so'rov yuborasiz, javobni o'qiysiz va kutilgan natija bilan solishtirasiz.
  Bu tizimni foydalanuvchi ko'zi bilan ko'rish uchun kerak: qaysi so'rov nima qaytaradi, xato qanday
  ko'rinadi, ichkarida nima bo'layotgani.

Har bir javobda ikki narsaga qarang:

1. **Status kodi**: `200` yaxshi, `201` yaratildi, `204` o'chirildi (javob tanasi bo'sh),
   `400` so'rovda xato, `404` topilmadi, `409` to'qnashuv (xona band), `503` hozir band (keyinroq urinib ko'ring),
   `500` serverda kutilmagan xato (bu doim xato, hech qaysi testda chiqmasligi kerak).
2. **Javob tanasi**: JSON'dagi maydonlar va qiymatlar. Xatolarda doim `title`, `status`, `detail` bo'ladi.

## 0. Tayyorgarlik

Uchta terminal oching, hammasi loyiha papkasida.

**1-terminal, Redis** (ochiq qoladi):
```bash
~/redis-stable/src/redis-server --port 6380 --save "" --appendonly no
```
Agar "Address already in use" chiqsa, Redis allaqachon ishlayapti: shu holicha qoldiring.

**2-terminal, toza baza va app** (ochiq qoladi):
```bash
php artisan migrate:fresh --seed          # bazani tozalaydi: faqat R7 (Standard) va R8 (Deluxe) qoladi
php artisan cache:clear                   # qidiruv keshi va /stats hisoblagichlari nolga
php artisan hotel:notifications --reset   # email navbati va uning hisoblagichlari nolga
php artisan serve --port=5080
```

**3-terminal**: buyruqlar shu yerda yoziladi. Email workerini hozircha **ishga tushirmang**: 7-bo'limda kerak bo'ladi.

- [ ] **0.1** `curl -s localhost:5080/` → `{"app":"Hotel booking API","contract":"http://localhost:5080/openapi.yaml","docs":"http://localhost:5080/docs", ...}`
- [ ] **0.2** `~/redis-stable/src/redis-cli -p 6380 ping` → `PONG`

## 1. Swagger bilan tanishish

Brauzerda oching: **http://localhost:5080/docs**

Bu Swagger UI: `docs/openapi.yaml` dagi API tavsifini sahifa ko'rinishida ko'rsatadi. Har bir yo'lni
ochib, **Try it out** → **Execute** bosib, haqiqiy so'rov yuborish mumkin. Pastda Swagger shu so'rovning
`curl` ko'rinishini ham beradi: uni terminalga ko'chirib ishlatish mumkin. Sahifa ochilishi uchun internet
kerak (Swagger fayllari unpkg.com dan yuklanadi), API'ning o'zi esa internetsiz ishlaydi.

- [ ] **1.1** Sahifa ochiladi, sarlavhada **Hotel booking API 1.3.0** turadi.
- [ ] **1.2** Beshta yo'l ko'rinadi: `GET /rooms/availability`, `POST /reservations`, `DELETE /reservations/{id}`,
  `GET /stats`, `GET /openapi.yaml`.
- [ ] **1.3** `POST /reservations` ni ochganda, pastdagi **Responses** ro'yxatida `201`, `400`, `409`, `503`
  bor: bu API'ning va'dasi (kontrakt). Keyingi testlarda haqiqiy javoblar shu ro'yxatga mos kelishi kerak.

Quyidagi testlarni **Swagger'da** yoki **terminalda** (`curl`) qilish mumkin, natija bir xil bo'ladi.
Terminal buyruqlari bu yerda yozilgan, chunki ularni ko'chirish oson.

## 2. Bo'sh xonalarni qidirish (R1, P07)

Qoida: stay "yarim ochiq" oraliq. Kirish kuni kiradi, chiqish kuni kirmaydi:
12–14 noyabr deganda 12- va 13-noyabr kechalari tushuniladi.

- [ ] **2.1 Bo'sh mehmonxona** — ikkala xona bo'sh
  ```bash
  curl -s "localhost:5080/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
  ```
  → `200` `{"checkIn":"2026-11-12","checkOut":"2026-11-14","rooms":[{"number":"R7","type":"Standard"},{"number":"R8","type":"Deluxe"}],"next":null}`

- [ ] **2.2 Sahifalab olish (pagination)** — bir sahifada bitta xona
  ```bash
  curl -s "localhost:5080/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14&limit=1"
  ```
  → `"rooms":[{"number":"R7",...}],"next":"R7"`. `next` keyingi sahifa qayerdan boshlanishini aytadi.

- [ ] **2.3 Keyingi sahifa**
  ```bash
  curl -s "localhost:5080/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14&limit=1&after=R7"
  ```
  → `"rooms":[{"number":"R8",...}],"next":null`. `null` boshqa sahifa yo'qligini bildiradi.

- [ ] **2.4 Teskari sanalar**
  ```bash
  curl -s "localhost:5080/rooms/availability?checkIn=2026-11-14&checkOut=2026-11-12"
  ```
  → `400` `{"title":"InvalidDates","status":400,"detail":"checkOut must be after checkIn."}`

- [ ] **2.5 Sana emas**
  ```bash
  curl -s "localhost:5080/rooms/availability?checkIn=salom&checkOut=2026-11-12"
  ```
  → `400` `InvalidDates`, `"detail":"checkIn and checkOut must be dates such as 2026-11-12."`

- [ ] **2.6 Noto'g'ri limit**
  ```bash
  curl -s "localhost:5080/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14&limit=0"
  ```
  → `400` `{"title":"InvalidRequest","status":400,"detail":"limit must be a whole number from 1 to 100."}`

## 3. Bron qilish (R2)

- [ ] **3.1 Maya R7 ni 12–14 noyabrga bron qiladi**
  ```bash
  curl -s -X POST -H 'Content-Type: application/json' --data @docs/requests/maya-r7.json localhost:5080/reservations
  ```
  → `201` `{"id":"R101","status":"Confirmed","notificationFailed":false}`

## 4. To'qnashuv qoidasi va xato so'rovlar (R3, P07)

Qoida: bitta xonada bitta kechada faqat bitta Confirmed bron bo'lishi mumkin.

- [ ] **4.1 Omar R7 ni 13–15 ga so'raydi**: 13-noyabr kechasi Mayaniki
  ```bash
  curl -s -X POST -H 'Content-Type: application/json' --data @docs/requests/omar-r7.json localhost:5080/reservations
  ```
  → `409` `{"title":"Unavailable","status":409,"detail":"The room is booked for at least one night of this stay."}`

- [ ] **4.2 Nora R7 ni 14–16 ga so'raydi**: Maya 14-noyabr ertalab chiqib ketadi, umumiy kecha yo'q
  ```bash
  curl -s -X POST -H 'Content-Type: application/json' -d '{"guestName":"Nora","guestEmail":"nora@example.com","room":"R7","checkIn":"2026-11-14","checkOut":"2026-11-16"}' localhost:5080/reservations
  ```
  → `201` `{"id":"R102","status":"Confirmed","notificationFailed":false}`. Bu "chiqish kuni bo'sh" qoidasining isboti.

- [ ] **4.3 Bir xil kirish va chiqish kuni (15–15)**
  ```bash
  curl -s -X POST -H 'Content-Type: application/json' --data @docs/requests/omar-r8.json localhost:5080/reservations
  ```
  → `400` `{"title":"InvalidDates","status":400,"detail":"checkOut must be after checkIn."}`

- [ ] **4.4 Mavjud bo'lmagan xona**
  ```bash
  curl -s -X POST -H 'Content-Type: application/json' -d '{"guestName":"Omar","guestEmail":"omar@example.com","room":"R9","checkIn":"2026-11-12","checkOut":"2026-11-14"}' localhost:5080/reservations
  ```
  → `400` `{"title":"UnknownRoom","status":400,"detail":"There is no room R9."}`

- [ ] **4.5 Maydonlar yetishmaydi**
  ```bash
  curl -s -X POST -H 'Content-Type: application/json' -d '{"guestName":"Omar"}' localhost:5080/reservations
  ```
  → `400` `InvalidRequest`, `"detail":"The body must be JSON with guestName, guestEmail, room, checkIn and checkOut."`

- [ ] **4.6 Sana formati noto'g'ri** (`12-11-2026`)
  ```bash
  curl -s -X POST -H 'Content-Type: application/json' -d '{"guestName":"Omar","guestEmail":"omar@example.com","room":"R8","checkIn":"12-11-2026","checkOut":"2026-11-14"}' localhost:5080/reservations
  ```
  → `400` `InvalidDates`, `"detail":"checkIn and checkOut must be dates such as 2026-11-12."`

- [ ] **4.7 Qidiruv yangilandi**: bron qilingandan keyin R7 ro'yxatdan chiqdi
  ```bash
  curl -s "localhost:5080/rooms/availability?checkIn=2026-11-12&checkOut=2026-11-14"
  ```
  → `"rooms":[{"number":"R8","type":"Deluxe"}]`

## 5. Bekor qilish va ko'rish (R4, R5)

- [ ] **5.1 Maya R101 ni bekor qiladi**
  ```bash
  curl -s -i -X DELETE localhost:5080/reservations/R101 | head -1
  ```
  → `HTTP/1.1 204 No Content` (javob tanasi bo'sh)

- [ ] **5.2 Ikkinchi marta bekor qilish**
  ```bash
  curl -s -X DELETE localhost:5080/reservations/R101
  ```
  → `404` `{"title":"NotFound","status":404,"detail":"There is no confirmed reservation R101."}`

- [ ] **5.3 Mavjud bo'lmagan bron** (`R999`) → `404` `NotFound`, `"detail":"There is no confirmed reservation R999."`

- [ ] **5.4 R7 yana bo'sh**: 2.1 dagi qidiruv yana `R7, R8` ni ko'rsatadi.

- [ ] **5.5 Bekor qilingan bron o'chib ketmaydi, tarix sifatida qoladi** (R4, R5)
  ```bash
  php artisan hotel:show R101
  php artisan hotel:show R102
  php artisan hotel:show R999
  ```
  → `R101: Maya, R7, 12 November - 14 November, Cancelled`
  → `R102: Nora, R7, 14 November - 16 November, Confirmed`
  → `No reservation with that id.`

## 6. Kesh va /stats (P08)

`/stats` app ichida nima bo'layotganini sanaydi: nechta qidiruv bo'ldi, bazaga nechta savol yuborildi,
nechtasi keshdan javob oldi.

- [ ] **6.1** `curl -s localhost:5080/stats` → sakkizta raqam: `searches`, `databaseQueries`, `cacheHits`,
  `cacheMisses`, `notificationsAccepted`, `notificationsRejected`, `notificationsCompleted`, `notificationsQueued`.

- [ ] **6.2 Ikkinchi qidiruv keshdan keladi.** Bir xil qidiruvni (2.1) ikki marta yuboring va har biridan
  keyin `/stats` ni oling. Birinchisidan keyin `cacheMisses` **1 ga** oshadi (bazadan olindi), ikkinchisidan
  keyin `cacheHits` **1 ga** oshadi. Shu payt `databaseQueries` **o'zgarmaydi**: kesh bazaga murojaat qilmaydi.

- [ ] **6.3 Bron keshni eskirtiradi.** Bron qiling (masalan, R8 ni 12–14 ga), keyin qidiring: R8 darhol
  yo'qoladi va `cacheMisses` oshadi. Eski nusxa ko'rsatilmaydi.

## 7. Email navbati va worker (P10)

Bron qilinganda email endi so'rov ichida yuborilmaydi: u navbatga qo'yiladi, `hotel:notifications`
worker esa keyinroq yuboradi. Navbatga ko'pi bilan **10 ta** email sig'adi. Joy bo'lmasa, email rad
etiladi va `notificationsRejected` da sanaladi. Bron esa baribir muvaffaqiyatli bo'ladi.

Toza boshlash uchun 2-terminalda serverni `Ctrl+C` bilan to'xtating va qayta ishga tushiring:
```bash
php artisan migrate:fresh --seed && php artisan cache:clear && php artisan hotel:notifications --reset
php artisan serve --port=5080
```

- [ ] **7.1 Worker'siz portlash.** 30 ta bronni ketma-ket yuboring:
  ```bash
  php tools/burst.php
  ```
  → `Accepted: 30`, `Rejected: 0`: hamma bron muvaffaqiyatli, har biri taxminan `60 ms`, jami taxminan `1 s`.
  → `/stats`: `"notificationsAccepted":10,"notificationsRejected":20,"notificationsCompleted":0,"notificationsQueued":10`.
  Navbat 10 tadan oshmadi, 20 ta email rad etildi va sanaldi.

- [ ] **7.2 Worker navbatni bo'shatadi.** 4-terminal oching:
  ```bash
  HOTEL_EMAIL_SECONDS=1 php artisan hotel:notifications
  ```
  → `Notification worker: one confirmation at a time, the queue holds 10 (redis). Ctrl+C drains, then stops.`
  Har soniyada bitta email yuboriladi. Bir necha marta `curl -s localhost:5080/stats` qiling:
  `notificationsCompleted` o'sadi, `notificationsQueued` kamayadi.

- [ ] **7.3 Hisob doim to'g'ri keladi:** `accepted = completed + queued`. Worker ayni paytda email yuborayotgan
  bo'lsa, farq ko'pi bilan **1** bo'ladi (bu email "yo'lda").

- [ ] **7.4 Muloyim to'xtatish (drain).** Navbatda emaillar turganida worker oynasida `Ctrl+C` bosing:
  ```
  Stopping with 10 confirmations accepted and 4 sent so far...
  Draining the notification queue: 6 to go
  Notification worker stopped.
  accepted=10 rejected=20 completed=10 queued=0
  Nobody was owed an email.
  ```
  Worker darhol o'chmadi: avval navbatdagi hamma emailni yubordi, keyin to'xtadi.

- [ ] **7.5 Drain'siz to'xtatish.** 7.1 ni takrorlang, keyin `php artisan hotel:notifications --no-drain`
  ni ishga tushirib, bir necha soniyadan keyin `Ctrl+C` bosing → `accepted == completed + queued: True (... still queued ...)`.
  Qolgan emaillar Redis'da qoladi, keyingi worker ularni yuboradi.

- [ ] **7.6 Bron emailni kutmaydi.** 2-terminalda serverni `HOTEL_EMAIL_SECONDS=1 HOTEL_QUEUE=none php artisan serve --port=5080`
  bilan qayta ishga tushiring (email so'rov ichida, P09 dagidek). Bitta bron qiling:
  `curl -s -o /dev/null -w '%{time_total}\n' -X POST ...` → taxminan `1.0` soniya.
  Oddiy `php artisan serve --port=5080` bilan esa → taxminan `0.06` soniya. Shu farq P10 ning asosiy maqsadi.

## 8. Ikki mehmon, bitta xona, bitta lahza (P09)

- [ ] **8.1 Ikki instance, bitta baza.** Bazani tozalang (`php artisan migrate:fresh --seed`). Ikkita app ishga tushiring:
  2-terminalda `HOTEL_SLOW_STEP=1 php artisan serve --port=5080`, 4-terminalda `HOTEL_SLOW_STEP=1 php artisan serve --port=5081`. Keyin:
  ```bash
  php tools/race-http.php http://localhost:5081
  ```
  → bittasi `201`, ikkinchisi `409`. Bazada faqat **bitta** Confirmed bron qoladi.

- [ ] **8.2 Baza qoidani o'zi qo'riqlaydi.** Ikki marta bron qilish SQL bilan to'g'ridan-to'g'ri urinilsa
  (o'z baza nomingiz va foydalanuvchingizni yozing):
  ```bash
  psql -d hotel_booking -c "INSERT INTO reservations (guest_id, room_id, check_in, check_out, status, created_at, updated_at) SELECT guest_id, room_id, check_in, check_out, 'Confirmed', now(), now() FROM reservations WHERE status = 'Confirmed' LIMIT 1;"
  ```
  → `ERROR:  conflicting key value violates exclusion constraint "reservations_no_double_booking"`

- [ ] **8.3 100 ta juft poyga** (ikkala serverni to'xtating):
  ```bash
  php artisan hotel:race --pairs=100 --force
  ```
  → `DOUBLE BOOKINGS=0`

## 9. Restart'dan keyin ma'lumot saqlanadimi (P07)

- [ ] **9.1** Bron qiling (3.1), serverni `Ctrl+C` bilan to'xtating, qayta ishga tushiring, keyin qidiring (2.1):
  bron joyida turadi, R7 band ko'rinadi. Ma'lumot PostgreSQL'da, app xotirasida emas.

## 10. Demo buyruqlari (P03, P09)

- [ ] **10.1** `php artisan hotel:demo` → to'qqiz qator, oxirgisi `Confirmation emails sent: 2`
- [ ] **10.2** `php artisan hotel:demo --race` → `Only one guest has R7.`
- [ ] **10.3** `php artisan hotel:demo --race --unprotected` → `Double booking! ...`: himoyasiz eski versiya
  qanday buzilganini xotirada ko'rsatadi, bazaga tegmaydi.

## 11. Avtomatik tekshiruvlar

- [ ] **11.1** `php artisan test` → `69 passed`
- [ ] **11.2** `bash check.sh` (server 5080 da ishlab tursin, bazani tozalaydi) → `Done: 31 passed, 0 failed.`
- [ ] **11.3** `bash tools/api-check.sh` (serverni to'xtating, u o'zinikini ishga tushiradi) → `Done: 11 passed, 0 failed.`

## Ma'lum cheklov (xato emas)

- **Redis o'chiq bo'lsa**, bronlar `500` qaytaradi va **hech narsa saqlanmaydi**. Sababi: `/stats`
  hisoblagichlari (P08) va email navbati (P10) Redis'da turadi. Ma'lumot buzilmaydi, lekin app ishlamaydi.
  Redis'ni yoqing va qayta urinib ko'ring.

## Topilgan xatolar

| Test | Nima qildim | Nima chiqdi | Nima kutilgan edi |
|---|---|---|---|
| | | | |
