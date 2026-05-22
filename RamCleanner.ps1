# Program Name: Venoux Ram Cleanner
# Program Version: 1.0.0
# Author: SimSool
# © 2026. SILENCE. All rights reserved.

# ==========================================
# 1. 환경 설정 및 전역 변수
# ==========================================
$ErrorActionPreference = 'Stop'

$executionLogs = [System.Collections.Generic.List[string]]::new()
$executionSteps = [System.Collections.Generic.List[PSCustomObject]]::new()
$memorySnapshotBefore = $null
$memorySnapshotAfter = $null
$hasAdministratorPrivileges = $true

# ==========================================
# 2. C# Win32 API 내부 타입 선언
# ==========================================
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class MemTools {
	[DllImport("psapi.dll", SetLastError = true)]
	public static extern bool EmptyWorkingSet(IntPtr hProcess);

	[DllImport("psapi.dll", SetLastError = true)]
	public static extern bool GetPerformanceInfo(out PERFORMANCE_INFORMATION pPerformanceInformation, int cb);

	[DllImport("ntdll.dll")]
	public static extern uint NtSetSystemInformation(int InfoClass, IntPtr Info, int Length);

	[DllImport("kernel32.dll", SetLastError = true)]
	public static extern bool SetSystemFileCacheSize(IntPtr MinimumFileCacheSize, IntPtr MaximumFileCacheSize, int Flags);

	[DllImport("kernel32.dll", SetLastError = true)]
	public static extern bool CloseHandle(IntPtr hObject);

	[DllImport("kernel32.dll")]
	public static extern IntPtr GetCurrentProcess();

	[DllImport("advapi32.dll", SetLastError = true)]
	public static extern bool OpenProcessToken(IntPtr ProcessHandle, uint DesiredAccess, out IntPtr TokenHandle);

	[DllImport("advapi32.dll", SetLastError = true)]
	public static extern bool LookupPrivilegeValue(string lpSystemName, string lpName, out LUID lpLuid);

	[DllImport("advapi32.dll", SetLastError = true)]
	public static extern bool AdjustTokenPrivileges(IntPtr TokenHandle, bool DisableAllPrivileges, ref TOKEN_PRIVILEGES NewState, uint BufferLength, IntPtr PreviousState, IntPtr ReturnLength);

	[StructLayout(LayoutKind.Sequential)]
	public struct LUID {
		public uint LowPart;
		public int HighPart;
	}

	[StructLayout(LayoutKind.Sequential)]
	public struct TOKEN_PRIVILEGES {
		public uint PrivilegeCount;
		public LUID Luid;
		public uint Attributes;
	}

	[StructLayout(LayoutKind.Sequential)]
	public struct SYSTEM_MEMORY_LIST_COMMAND {
		public uint Command;
	}

	[StructLayout(LayoutKind.Sequential)]
	public struct PERFORMANCE_INFORMATION {
		public int cb;
		public UIntPtr CommitTotal;
		public UIntPtr CommitLimit;
		public UIntPtr CommitPeak;
		public UIntPtr PhysicalTotal;
		public UIntPtr PhysicalAvailable;
		public UIntPtr SystemCache;
		public UIntPtr KernelTotal;
		public UIntPtr KernelPaged;
		public UIntPtr KernelNonpaged;
		public UIntPtr PageSize;
		public int HandleCount;
		public int ProcessCount;
		public int ThreadCount;
	}

	public static uint RunMemoryCommand(uint command) {
		SYSTEM_MEMORY_LIST_COMMAND cmd = new SYSTEM_MEMORY_LIST_COMMAND { Command = command };
		IntPtr ptr = Marshal.AllocHGlobal(Marshal.SizeOf(cmd));
		try {
			Marshal.StructureToPtr(cmd, ptr, false);
			return NtSetSystemInformation(80, ptr, Marshal.SizeOf(cmd));
		} finally {
			Marshal.FreeHGlobal(ptr);
		}
	}

	public static bool ClearFileCache() {
		return SetSystemFileCacheSize((IntPtr)(-1), (IntPtr)(-1), 0);
	}
}
"@

# ==========================================
# 3. 유틸리티 및 권한 제어 함수
# ==========================================
function Get-LastWin32ErrorText {
	$errorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
	if ($errorCode -eq 0) { return 'last_error=0x00000000 (0)' }
	return ('last_error=0x{0:X8} ({1})' -f $errorCode, $errorCode)
}

function Format-NtStatus([uint32]$ntStatus) {
	if ($ntStatus -eq 0) { return 'ntstatus=0x00000000 (0)' }
	return ('ntstatus=0x{0:X8} ({1})' -f $ntStatus, $ntStatus)
}

function Enable-Privilege([string]$privilegeName) {
	$TOKEN_QUERY = 0x0008
	$TOKEN_ADJUST_PRIVILEGES = 0x0020
	$SE_PRIVILEGE_ENABLED = 0x0002

	$tokenHandle = [IntPtr]::Zero
	$isTokenOpened = [MemTools]::OpenProcessToken([MemTools]::GetCurrentProcess(), ($TOKEN_ADJUST_PRIVILEGES -bor $TOKEN_QUERY), [ref]$tokenHandle)
	if (-not $isTokenOpened) {
		return [PSCustomObject]@{ success = $false; details = 'Failed to open process token; ' + (Get-LastWin32ErrorText) }
	}

	try {
		$luid = New-Object MemTools+LUID
		if (-not [MemTools]::LookupPrivilegeValue($null, $privilegeName, [ref]$luid)) {
			return [PSCustomObject]@{ success = $false; details = "Failed to lookup privilege value ($privilegeName); " + (Get-LastWin32ErrorText) }
		}

		$tokenPrivileges = New-Object MemTools+TOKEN_PRIVILEGES
		$tokenPrivileges.PrivilegeCount = 1
		$tokenPrivileges.Luid = $luid
		$tokenPrivileges.Attributes = $SE_PRIVILEGE_ENABLED
		
		$isAdjusted = [MemTools]::AdjustTokenPrivileges($tokenHandle, $false, [ref]$tokenPrivileges, 0, [IntPtr]::Zero, [IntPtr]::Zero)
		$lastWin32Error = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
		return [PSCustomObject]@{
			success = ($isAdjusted -and $lastWin32Error -eq 0)
			details = ('AdjustTokenPrivileges=' + $isAdjusted + '; last_error=' + $lastWin32Error)
		}
	} finally {
		if ($tokenHandle -ne [IntPtr]::Zero) { [void][MemTools]::CloseHandle($tokenHandle) }
	}
}

# ==========================================
# 4. 메모리 상태 측정 함수
# ==========================================
function Get-PerfCounterBytes([string]$counterName) {
	$perfCounter = $null
	try {
		$perfCounter = New-Object System.Diagnostics.PerformanceCounter('Memory', $counterName, $true)
		return [uint64][Math]::Max(0, [Math]::Round($perfCounter.NextValue()))
	} catch {
		return $null
	} finally {
		if ($perfCounter -ne $null) { $perfCounter.Close(); $perfCounter.Dispose() }
	}
}

function Get-MemorySnapshot {
	$perfInfo = New-Object MemTools+PERFORMANCE_INFORMATION
	$perfInfo.cb = [Runtime.InteropServices.Marshal]::SizeOf([type][MemTools+PERFORMANCE_INFORMATION])
	
	$isSuccess = [MemTools]::GetPerformanceInfo([ref]$perfInfo, $perfInfo.cb)
	if (-not $isSuccess) {
		throw ('GetPerformanceInfo API call failed; ' + (Get-LastWin32ErrorText))
	}

	$pageSize = [uint64]$perfInfo.PageSize.ToUInt64()
	$totalPhysicalRam = [uint64]$perfInfo.PhysicalTotal.ToUInt64() * $pageSize
	$availablePhysicalRam = [uint64]$perfInfo.PhysicalAvailable.ToUInt64() * $pageSize
	$usedPhysicalRam = if ($totalPhysicalRam -gt $availablePhysicalRam) { $totalPhysicalRam - $availablePhysicalRam } else { 0 }
	$systemCacheRam = [uint64]$perfInfo.SystemCache.ToUInt64() * $pageSize

	$standbyCore = Get-PerfCounterBytes 'Standby Cache Core Bytes'
	$standbyNormal = Get-PerfCounterBytes 'Standby Cache Normal Priority Bytes'
	$standbyReserve = Get-PerfCounterBytes 'Standby Cache Reserve Bytes'
	$modifiedRam = Get-PerfCounterBytes 'Modified Page List Bytes'
	$cacheBytes = Get-PerfCounterBytes 'Cache Bytes'

	$standbyValues = @($standbyCore, $standbyNormal, $standbyReserve) | Where-Object { $_ -ne $null }
	$standbyRam = $null
	if ($standbyValues.Count -gt 0) {
		$standbyRam = [uint64](($standbyValues | Measure-Object -Sum).Sum)
	}

	$cachedRam = $systemCacheRam
	if ($standbyRam -ne $null -and $modifiedRam -ne $null) {
		$cachedRam = [uint64]($standbyRam + $modifiedRam)
	} elseif ($cacheBytes -ne $null) {
		$cachedRam = [uint64]$cacheBytes
	}

	return [PSCustomObject]@{
		total_ram = $totalPhysicalRam
		used_ram = $usedPhysicalRam
		available_ram = $availablePhysicalRam
		cached_ram = $cachedRam
		standby_ram = $standbyRam
		modified_ram = $modifiedRam
		system_cache_ram = $systemCacheRam
	}
}

# ==========================================
# 5. 로깅 및 추적 헬퍼 함수
# ==========================================
function Add-Log([string]$message) {
	$executionLogs.Add(((Get-Date).ToString('HH:mm:ss.fff') + ' ' + $message))
}

function Add-Step([string]$stepName, [bool]$isSuccess, [string]$executionDetails) {
	$executionSteps.Add([PSCustomObject]@{
		step_name = $stepName
		success = $isSuccess
		details = $executionDetails
	})
	Add-Log ("[$stepName] -> $executionDetails")
}

# ==========================================
# 6. 메인 최적화 비즈니스 로직 실행
# ==========================================

# 6.1 최적화 전 메모리 측정
try {
	$memorySnapshotBefore = Get-MemorySnapshot
	Add-Log 'Successfully captured initial memory snapshot.'
} catch {
	Add-Log ('Initial memory snapshot failed: ' + $_.Exception.Message)
}

# 6.2 보안 토큰 권한 활성화
$profilePrivilegeResult = Enable-Privilege 'SeProfileSingleProcessPrivilege'
$quotaPrivilegeResult = Enable-Privilege 'SeIncreaseQuotaPrivilege'
Add-Log ('SeProfileSingleProcessPrivilege token status: ' + $profilePrivilegeResult.details)
Add-Log ('SeIncreaseQuotaPrivilege token status: ' + $quotaPrivilegeResult.details)

# 6.3 프로세스 워킹 셋 초기화
$workingSetClearedCount = 0
$workingSetFailedCount = 0
try {
	$processList = [System.Diagnostics.Process]::GetProcesses()
	foreach ($currentProcess in $processList) {
		try {
			$processHandle = $currentProcess.Handle
			if ($processHandle -ne [IntPtr]::Zero) {
				if ([MemTools]::EmptyWorkingSet($processHandle)) { $workingSetClearedCount++ } else { $workingSetFailedCount++ }
			}
		} catch {
			$workingSetFailedCount++
		} finally {
			if ($currentProcess -ne $null) { $currentProcess.Dispose() }
		}
	}
	Add-Step 'EmptyProcessWorkingSets' $true ('cleared_processes=' + $workingSetClearedCount + '; skipped_or_failed=' + $workingSetFailedCount)
} catch {
	Add-Step 'EmptyProcessWorkingSets' $false $_.Exception.Message
}

# 6.4 커널 메모리 리스트 커맨드 호출 (NtSetSystemInformation)
try {
	$ntStatus = [MemTools]::RunMemoryCommand(2)
	Add-Step 'NtSetSystemInformation_MemoryEmptyWorkingSets' ($ntStatus -eq 0) (Format-NtStatus $ntStatus)
} catch {
	Add-Step 'NtSetSystemInformation_MemoryEmptyWorkingSets' $false $_.Exception.Message
}

try {
	$ntStatus = [MemTools]::RunMemoryCommand(3)
	Add-Step 'NtSetSystemInformation_MemoryFlushModifiedList' ($ntStatus -eq 0) (Format-NtStatus $ntStatus)
} catch {
	Add-Step 'NtSetSystemInformation_MemoryFlushModifiedList' $false $_.Exception.Message
}

try {
	$ntStatus = [MemTools]::RunMemoryCommand(4)
	Add-Step 'NtSetSystemInformation_MemoryPurgeStandbyList' ($ntStatus -eq 0) (Format-NtStatus $ntStatus)
} catch {
	Add-Step 'NtSetSystemInformation_MemoryPurgeStandbyList' $false $_.Exception.Message
}

# 6.5 시스템 파일 캐시 해제
try {
	$isCacheCleared = [MemTools]::ClearFileCache()
	$cacheExecutionDetails = if ($isCacheCleared) { 'result=True; last_error=0' } else { 'result=False; ' + (Get-LastWin32ErrorText) }
	Add-Step 'SetSystemFileCacheSize' $isCacheCleared $cacheExecutionDetails
} catch {
	Add-Step 'SetSystemFileCacheSize' $false $_.Exception.Message
}

# 6.6 정리 대기 및 최종 메모리 측정
Start-Sleep -Milliseconds 1500

try {
	$memorySnapshotAfter = Get-MemorySnapshot
	Add-Log 'Successfully captured post-optimization memory snapshot.'
} catch {
	Add-Log ('Post-optimization memory snapshot failed: ' + $_.Exception.Message)
}

# 6.7 통계 검증 및 결과 출력 준비
$purgeStepVerification = $executionSteps | Where-Object { $_.step_name -eq 'NtSetSystemInformation_MemoryPurgeStandbyList' } | Select-Object -First 1
$isPurgeStepSucceeded = [bool]($purgeStepVerification -and $purgeStepVerification.success)
$freedMemoryMb = 0

if ($memorySnapshotBefore -ne $null -and $memorySnapshotAfter -ne $null -and $memorySnapshotBefore.cached_ram -ne $null -and $memorySnapshotAfter.cached_ram -ne $null) {
	$freedMemoryBytes = [int64]$memorySnapshotBefore.cached_ram - [int64]$memorySnapshotAfter.cached_ram
	if ($freedMemoryBytes -gt 0) {
		$freedMemoryMb = [int][Math]::Round($freedMemoryBytes / 1MB)
	}
}

$result = [PSCustomObject]@{
	success = $isPurgeStepSucceeded
	elevated = $hasAdministratorPrivileges
	before = $memorySnapshotBefore
	after = $memorySnapshotAfter
	freed_mb = $freedMemoryMb
	execution_steps = $executionSteps.ToArray()
	privileges = [PSCustomObject]@{
		SeProfileSingleProcessPrivilege = $profilePrivilegeResult
		SeIncreaseQuotaPrivilege = $quotaPrivilegeResult
	}
	logs = $executionLogs.ToArray()
}

$result | ConvertTo-Json -Depth 8 -Compress