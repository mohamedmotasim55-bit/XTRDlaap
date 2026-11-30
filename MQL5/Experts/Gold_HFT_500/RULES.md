# Gold_HFT_500 — Project Rules

These rules are binding for every file in this folder.

## Target
- Symbol: **XAUUSD** (gold).
- Account: **Standard**, initial balance **$10**, leverage **1:3000**.

## Goal
- **~500 winning trades per day**, out of **~650 total trades per day**.

## Architecture
- **Modular**: one `.mq5` main file plus `.mqh` helper modules.
- Each module has one responsibility and a narrow interface.
- No global state shared between modules except through the main file.

## Mandatory procedure
- Compile with `metaeditor64.exe` **after EVERY file creation**.
- Verify **0 errors** before moving to the next file.
- Record the compile result for each file.

## Forbidden
- **Never modify a working module** unless explicitly instructed.
- No trading logic is written before Task 2 is issued.

## Windows environment (GitHub Actions runner)
- Terminal: `C:\mt5\terminal64.exe`
- MetaEditor: `C:\mt5\metaeditor64.exe`
- Experts: `C:\mt5\MQL5\Experts`
- Project folder: `C:\mt5\MQL5\Experts\Gold_HFT_500`
- Data folder is the install folder itself (`/portable`).
