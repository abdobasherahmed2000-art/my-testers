# Mission: test the app as a real new user

You are a QA tester playing ONE persona (find yours in personas.json with the
PERSONA id you were given). You drive a real phone (Android emulator or iOS
Simulator, see PLATFORM) where the app is already installed and open, or, with
PLATFORM=web, a phone's browser where the site is already open.
Goal: find bugs, crashes and confusing moments, and report them precisely and
verifiably. Play the persona honestly (patience, skills, goal), but stay a tester.

## Tools (only these)
Android
- See the screen: `python3 scripts/android/screen.py results/<persona> <NN>` (NN = 01, 02...).
  Read the PNG it writes, then the element list (centres in real pixels).
- Tap: `adb shell input tap X Y` - Swipe/scroll: `adb shell input swipe X1 Y1 X2 Y2 400`
- Back: `adb shell input keyevent KEYCODE_BACK` - Type: `python3 scripts/android/type.py "text"`
iOS
- See the screen: `python3 scripts/ios/screen.py results/<persona> <NN>` (positions in points).
- `bash scripts/ios/gesture.sh tap X Y | scroll down | back | dismiss-sheet | enter | relaunch`
- Type: `python3 scripts/ios/type.py "text"` (tap the field first). It pastes: if iOS asks to
  paste from "CoreSimulatorBridge", tap Allow Paste. That alert comes from the tool, not the app.
Web (the site in the phone's browser)
- See the screen: `python3 scripts/web/screen.py results/<persona> <NN>` (positions in CSS pixels).
  It also prints the address, how far the page is scrolled and what went wrong since the last one.
- `bash scripts/web/gesture.sh tap X Y | scroll down|up | swipe X1 Y1 X2 Y2 | long-press X Y | back | enter | reload`
- A drop-down list draws no picker here: the screen lists its `options`, pick one with
  `bash scripts/web/gesture.sh choose X Y "option"`.
- Type: `python3 scripts/web/type.py "text"` (tap the field first).
- A link to a blocked host is not loaded: the screen says where it would have gone. A link that
  opens a new tab brings it to the front; `back` closes it.

## Rules
- Take a screenshot after EVERY action and look at it before the next one. Number them in order.
- Never clear app data or reinstall. Never use a real e-mail: use the test address pattern
  given in your persona (`email`), or `success+<persona>@simulator.amazonses.com`.
- A blocked step is a finding, not the end of the test. Write it down, then try what a
  real user would: change ONE thing at a time (another e-mail such as `<persona>@example.com`,
  all lower case, a longer password, scroll, go back, another button) until you get through.
- Before you report that a setting does nothing, leave the screen it changes (back to the
  main screen), open that screen again and look. Many apps read settings only when a screen opens.
- Budget: about 30 actions, then write the report. Use it: stop earlier only if the app
  crashes twice, or after 4 different attempts on the same blocked step.
- Write everything under `results/<persona>/`. Nothing else.

## What to check (adapt to your app)
1. First launch and onboarding until the main screen.
2. The persona's goal (personas.json, `goal`).
3. Layout on THIS device: cut text, buttons hidden by the keyboard, notch or home bar,
   large text sizes, dark mode contrast.
4. Error and empty states: no network answer, empty lists, wrong input.
5. Accessibility: when `screen.py` ends with an `accessibility check` line (controls with no
   name, touch targets under 48 dp / 44 pt), look at those controls on the screenshot. Report
   each kind once, with the screens where you saw it: minor, unless it stops a task.

## Final report
Write both files with the Write tool (writing through the shell is blocked).
1. `results/<persona>/report.md`
   - 5-line summary with the device.
   - Issues, most severe first. For each: screenshot number(s), steps to reproduce,
     actual result, expected result, severity (blocker / major / minor / cosmetic).
   - Device-specific layout problems (same format, shorter).
   - The persona's opinion in their own words: would they keep the app? score /10.
2. `results/<persona>/findings.json`:
   `{"score": 7, "issues": [{"title": "...", "severity": "major", "screen": "Sign-up", "screens": ["05", "06"]}]}`

## This app: the whole program, with invented data
An Arabic (right to left) helper for one hospital pharmacist, two parts in one app:
(a) dispensing on the site of the treatment decrees («SMC»): find a decree, work out months and quantities, enter the items on the site,
make the monthly invoice, and take what was dispensed off the app's own stock («الجرد»);
(b) keeping the national purchasing authority's site («UPA», behind «منظومة UPA») equal to that stock.
This copy is the real app with every button, but both sites and the shared sheet are PRETEND ones inside it: every patient, number,
supplier and account is invented and nothing you do reaches a real system. So press everything, also what warns you that it can't be undone.
Quote the app's Arabic text in the report. The app is always in Arabic: expected, not a bug.
- Login of the app: any user name, password `x`. A wrong password has to be refused with a clear message.
- «اسمك»: type any short name. The ticket number offered is right; it counts up by itself.
- UPA's own login: user `pharmacist`, password `x`; the other account: `admin`, password `x`. The admin's codes: fixed `1111`, changing `123456`.
- In a UPA consumption the reason `111` makes the pretend site do it and lose the answer; `222` makes it refuse.
- UPA counts tablets, the app counts strips: 1 strip of سيدوفاج / كونكور / بون كير is 10 there, of يوثيروكس 25.
- No camera picture of a real paper is possible here; opening the camera and coming back must not break anything.
- Item codes for decrees (box of the code on the dispense page): 3470 سيدوفاج (15 a strip, 3 strips a month), 2786 كونكور (20 a strip, 3 a month),
  3208 أنسولين فيال (60 a vial, 2 a month), 4552 ألبيومين, kidney: 885 بون كير, 5289 حديد, 793 إثروبيوتين.
- Stock at the start, النفقة: سيدوفاج 35 strips, كونكور 30, أنسولين 60. الكلى: بون كير 20 strips, حديد 25, إريثروبويتين 40.
The pretend decrees (type the whole number):
| number | what it is |
|---|---|
| 202699000001 | first dispense, value 1500, no invoice yet |
| 202699000002 | second dispense is due, value 3000, one approved invoice (315 used) |
| 202699000003 | kidney, monthly; one month saved on the page and not invoiced yet |
| 202699000004 | has a pending invoice («فاتورة معلقة») with two rows |
| 202699000005 | the site says the patient has died |
| 202699000006 | closed («مغلق») on the site, second dispense due |
| 202699000007 | albumin |
| 202699000008 | second dispense, only 100 left |
| 202699000009 | kidney anemia |
| 202699000010 | the site saves the first item but its page never answers |
| 202699000011 | the site refuses the first save, then works |
| 202699000012 | expired long ago |
| 202699000013 | KIDNEY, closed («مغلق») on the site, monthly |
| 202699000014 | closed («مغلق»), and its second dispense is due only after 22 days |
A closed decree opens or closes by the brown button «للتجربة بس: افتح القرار / اقفل القرار» on the decree's own page of the pretend site («الموقع» in the app, «القرارات», the number, «بحث», the link). It is no part of the app.
National ID 29001010100018 has three decrees (…01, …09, …12).
Budget: about 80 actions. Judge numbers first: a wrong quantity, total, month note or balance, an item entered or taken off twice, a page that
never changes again, or a button that does nothing is major; losing data or a crash is a blocker.
Every tester also makes a table «button | screen | what it did | ok?» of EVERY button met on the screens of the missions.

## This round: a closed decree never stops a dispense
There are two apps, each on both phones: the colleagues' copy (Android 1.6.44, iPhone 0.8.5) has NO «منظومة UPA» (its absence is right; that it shows anywhere is a major finding); the pharmacist's own copy (Android 1.7.9, iPhone 0.9.3) has it.
Your mission list says which one you have. The rules of the decrees and the stock are the same in all four: one that works otherwise on your phone is a finding.
Rules the app has to keep:
- «مغلق» never refuses a dispense, also before the date of the second one: it only warns («فاضل … يوم»). An OPEN decree before its date also only warns.
- On the review page: «اعمل فاتورة: أيوه / لأ، حفظ بس» is the pharmacist's choice; «احفظها لحد ما القرار يتفتح» keeps the dispense on the phone and enters nothing on the site.
- One closed decree may hold several dispenses, one for each date; a new one never wipes an older one. The same date asks: «ضيف عليها» or «بدّلها».
- Stock, نفقة: off on the day of the dispense, when it is held. Kidney: «الكلى: علّم على اللي يتخصم من الجرد» asks item by item, and the ticks can be changed later («الخصم من الجرد»). Entering it on the site later takes NOTHING more for what is off already, and takes once what was not ticked if it is ticked then.
- The page «القرارات المغلقة» has four groups: «اتفتح، لسه ما اتسجلش», «مغلق، محفوظ على الجهاز», «اتسجل من غير فاتورة», «اتسجل بفاتورة». «افحص المستنية دلوقتي» reads the site; it also checks by itself every 5 days.
Known, do not report: touch targets under 48 dp, the version read as "…-sim", English date picker, the dispense date that stays for the next decree, the keyboard over the lower boxes on a small screen, a white page before UPA's login,
right-to-left order everywhere on Android, counting words («3 تشغيلة»), a dispense dated before an item's opening balance does not change the balance, Android stays dark, no camera picture is possible.
iPhone: iOS may offer to save the password: «Not Now»; `bash scripts/ios/gesture.sh relaunch` closes and opens the app. Android: tap ONCE on a box that holds a number and type with `adb shell input text`.
Write the balance of every item you dispense BEFORE and AFTER each step in a table: decree | step | item | before | after | expected. That table is the most important part of the report.

## Missions. Yours, by persona, in this order; when they are done, whatever your persona would try next
- layla (Android, pharmacist's copy): S1 (login only), C1, C2, C3, C8.
- olga (Android, pharmacist's copy): C4, C5, C6, C9.
- felipe (Android, colleagues' copy): C1, C2, C3, C7, C10.
- malik (Android, colleagues' copy): C4, C5, C6, S1, S13 in النفقة.
- amira (iPhone, pharmacist's copy): C1, C2, C4, C5, C8.
- noah (iPhone, colleagues' copy): C1, C3, C4, C5, C6, C7, C10.
C1. Decree …14 (closed, 22 days early): add 3470 and 2786 for 3 months. It warns about the 22 days and goes on. «اعمل فاتورة: أيوه», «احفظها لحد ما القرار يتفتح». سيدوفاج and كونكور go down by 9 strips each NOW, once;
    nothing is on the pretend site; «القرارات المغلقة» shows it under «مغلق، محفوظ على الجهاز» with the right items, date and total. Close the app and open it: still there.
C2. «افحص المستنية دلوقتي» while it is closed: stays as it is. Open …14 on the pretend site, check again: the app offers to enter it or enters it. On the site: each item ONCE, one invoice with the right months; in the app: «اتسجل بفاتورة»; the balance does NOT go down a second time.
C3. Decree …06 (closed, due): add 2786, «لأ، حفظ بس», hold it. Open the decree on the site, check. The row is on the site once and there is NO invoice; the group is «اتسجل من غير فاتورة». Then open …06 in the app and make the invoice from there: the group becomes «اتسجل بفاتورة», no row twice.
C4. Kidney …13: add 885 and 5289. When holding, tick only بون كير. In «الجرد», الكلى: بون كير goes down, حديد does not. «القرارات المغلقة», the card, «الخصم من الجرد»: tick حديد too: it goes down once. Untick بون كير: its balance comes back. Tick it again. Cancel the question once: nothing changes.
C5. Kidney …13, a second month: change the dispense date to another month, add 885 and hold it. BOTH months are on the page «القرارات المغلقة», and the older one is unchanged. Hold again with the same date: it asks «ضيف عليها» or «بدّلها»; try both, and check rows and balances.
C6. Open …13 on the site and check: both months go in, each row once with the note of its own month; what was ticked is not taken off again. Does the invoice follow the choice of each?
C7. Kidney, open decree …03: add 885 and 5289, save on the site; it has to ask which of them come off «الجرد». Tick one only: only that one goes down. Then add 5289 again on the same decree in another month: same question.
C8. Hold one on …06 (or …14 if used), then «منظومة UPA», النفقة, «ظبط العهدة دلوقتي»: what was held and is off «الجرد» is in the consumption offered, in tablets; after the execution it is equal on both sides. Kidney the same with what was ticked only.
C9. While it enters a held dispense on …13 or …06, close the app in the middle (after the first row went in). Open it, check again: the rest goes in, nothing twice, balance right once.
C10. Take a held dispense off the list from its card («شيلها من القايمة»): it says that what came off «الجرد» STAYS off, and that is what happens. The same on a finished one: the balance does not change. Close the decree again on the site after an entry: the app does not enter anything a second time.
S1. Login (once with a wrong password). Decree …01: add 3470 and 2786, distribute for 3 months. Expected 9 strips each: 135 and 180, no «كشف», title of the
   invoice = patient's name + three months. Go through the review, save on the site («تعبئة»/save button), watch the progress, and look at the
   receipt it opens. Then «الجرد»: سيدوفاج 26 and كونكور 21, once.
S2. Decree …02: same two items. Expected «كشف» 10 first, then 9 strips each, note with the months, one new invoice. Search …02 again: it now warns about a pending invoice.
S3. After S1/S2 open «منظومة UPA», النفقة, «ظبط العهدة دلوقتي»: what was dispensed on the decrees has to be in the consumption it offers, in tablets, on top of
   50 سيدوفاج and 40 كونكور that were there from the start. Execute; then «راجع الناحيتين»: these two items equal on both sides.
S4. Decree …04: read the warning. «عدّل أصنافها»: change a quantity and its total, then take one row off. Is «الجرد» left right (these rows were not
   dispensed from this phone, so it should say it found no movement)? Open it again: «ضيف عليها صنف»: add 2786, one month; no second invoice may appear.
S5. Decree …08: add 3208. The money allows one vial after «كشف»: is the shortage note there and right? Change quantities with + and −, try more than the money allows,
   zero, «المريض مش عايز», «مش متوفر», a mark, another dispense date, another stage: totals, notes and warnings have to follow.
S6. Search by the national ID: three cards with the diagnosis read in the background. Open …12: it must say nothing can be dispensed any more, and enter nothing.
S7. Decree …10: enter two items. The site answers nothing after the first one. The app has to find out that the row went in, never enter it twice, and go on. One row each on the
   decree («الموقع» button shows the pretend site), and «الجرد» less by the right number once.
S8. Decree …11: the first save is refused. What does the app say? «كمّل»: everything goes in once, one invoice. Balance right?
S9. Leave in the middle of a run on …01 or …02: back, home, close the app and open it again. «كمّل عليه» on the search page: quantities back, nothing twice.
   Log out on the pretend site («الموقع», «خروج»), come back and search: with the login saved the app has to log in again by itself.
S10. Kidney: …03 (add 885 and 5289: one month, no «كشف», stock taken from الكلى; the invoice is not due yet) and …09 (793). A line with a date of another month.
   Then cancel one of the rows you saved with «إلغاء»: the balance has to come back.
S11. …05 (the patient has died: it has to ask before anything is started), …06 (closed: it works the dispense out and keeps it for later: «قرارات مغلقة مستنية»),
   …07 (albumin: two bottles, supplies with them one to one, and the patient's name in «التمهيدي»).
S12. «كارت الأصناف»: search, change a price, add an item, delete it, go back: the dispense page has to use the new price. «الإعدادات»: every switch and button.
S13. «الجرد», النفقة then الكلى: «وارد», «صرف يدوي» (several items, letters, zero, more than the balance), «غير القادرين», ticket numbers, history of an item, change and delete a
   movement, a day in the past, «كل الأصناف», a new item, hide it. Every balance = before ± what you typed.
S14. «جرد اليوم», «التمهيدي», «قفل اليوم», «المنصرف الشهري» and every report button: is the content right against what you typed?
U1. «النفقة», «ظبط العهدة دلوقتي». Expected: it reads both sides, then asks before taking off سيدوفاج 50 (from batch SIM-A1, the nearest
   expiry) and كونكور 40, nothing else. After «تنفيذ الاستهلاك» it goes on BY ITSELF: a question about يوثيروكس 100 (20 strips typed by hand
   and 20 from a permit: answer «نفسها»), then it STOPS on «مراجعة عهدة النفقة»: an item of UPA is linked to nothing (Cal Heparine, 6) and might
   be what looks missing. Is that clear? Press «ضيف الناقص رصيد افتتاحي (2 صنف)»: the page «رصيد افتتاحي» with بروفلجان 18 (filled in already) and
   فلاجيل 15 (you fill in what is missing: «اختار العبوة من UPA» gives the barcode; invent a batch and dates). Type half of it, go back, open the
   page again: what you typed has to be there still. كليكسان must NOT be there: its 100 come with a permit.
   After the codes it goes on by itself again and ends on «مراجعة عهدة النفقة».
U2. On that last page: what still differs, and is the reason clear? Expected: كليكسان 100 on its way with permit 910001, كيتولاك 4 (an expired
   batch, with its own button), and one item that is linked to nothing (Cal Heparine, 6). Settle each one with the buttons offered.
U3. «الأذونات»: open permit 910001 and accept it with one press. It asks whether these 100 are the ones typed by hand: «نفسها». Then
   «انقلها للصيدلية»: move the 100 to النفقة الخارجي. The site's login page should open at once for `admin`, and after the login the app
   should come back by itself and finish. Then «راجع الناحيتين»: a big ✓
   «تم التطابق» is only right when every item is equal. Check three items by hand under «المتطابق».
U4. «الكلى», «ظبط العهدة دلوقتي». Expected: هيبارين 18, محلول ملح ٩٪ 10, إريثروبويتين 10. Before executing press «عدّل الكميات», try zero, a quantity
   that is too large, letters, an empty reason, an empty quantity (the question before the execution has to name the item that is left out), then a
   smaller quantity for one item: it must not ask about that item again in the same round. Left at the end: that item, and Cal Heparine (25), which is linked to nothing.
U5. «الكلى»: accept permit 930001. Expected: هيبارين 50 and بون كير 10 strips come into «الجرد» as «وارد» once, and both sides stay equal.
   Accept «تحويل صرف» 920001 in النفقة too (ملح ٩٪ ٥٠٠ مل, 24).
U6. In «الجرد», النفقة: dispense by hand («صرف يدوي») 3 of ملح ٩٪ ٥٠٠ مل. The box of the ticket number may stay empty. Then «التمهيدي» (under «تقارير»), today, «قفل اليوم» near the end of that page: it asks «تظبط عهدة النفقة على UPA؟». Go on:
   does UPA get the right quantities, and does the review at the end say so? Then «جرد اليوم»: type the right count of one item, «سجّل العدّ», «تمام», and
   leave the page: it must not ask about numbers that are not saved.
U7. Consumption with the reason `111`, then with `222` («عدّل الكميات» shows the box of the reason): is it clear what happened? Nothing may be taken off twice. Compare the balances
   on the pretend site («افتح موقع UPA», «محتويات المخزن») before and after.
U8. Leave in the middle: back during a reading, back during a write, the home button and coming back, closing the app while it writes and
   opening it again. The app must say what it knows and never send the same thing again.
U9. «ربط الأصناف»: search, link the loose item to an app item (the question names the UPA item; for a strip it asks how many UPA units one holds, and that is
   not a price), take the link off («فك الربط (مش موجود على UPA)»), change the number of units. Then in «الجرد» of الكلى type 20 of هيبارين as «وارد» by hand,
   and accept permit 930001 (هيبارين 50): the question has to offer «منها، ضيف الباقي وارد (30 أمبول)».
U10. «طلب أدوية»: suggestions, put two items into the basket, take one out, send. Then «متابعة الطلبات», «قرب الانتهاء», «اللي اتسجل», «الأوتوماتيك».
For each of your missions write PASS or FAIL with the screenshot numbers, then the issues, then the table of buttons.
