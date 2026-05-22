<h1 align="center">Venoux Ram Cleaner</h1>

<p align="center">
	A lightweight Windows memory cleaner written in pure C# and PowerShell.
</p>

---

## Features

- Clear process working sets
- Purge standby memory
- Flush modified page list
- Clear system file cache
- Uses native Windows APIs
- Detailed execution logs
- Administrator privilege detection
- Pure C# implementation without external dependencies

---

## Files

- `RamCleanner.cs` → Main C# source code
- `RamCleanner.ps1` → PowerShell version

---

## How It Works

Venoux Ram Cleaner uses several native Windows memory management APIs:

- `EmptyWorkingSet`
- `NtSetSystemInformation`
- `SetSystemFileCacheSize`

The cleaner attempts to reduce cached and standby memory usage by invoking low-level memory cleanup operations.

---

## Requirements

- Windows
- .NET Framework / .NET SDK
- Administrator privileges recommended

---

## Build

Compile using:

```bash
csc RamCleanner.cs
