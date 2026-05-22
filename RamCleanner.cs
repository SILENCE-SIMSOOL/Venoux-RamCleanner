/*
 Program Name: Venoux Ram Cleanner
 Program Version: 1.0.0
 Author: SimSool
 © 2026. SILENCE. All rights reserved.
*/

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Threading;

class RamCleanner
{
	static void Main(string[] args)
	{
		Console.WriteLine("Venoux Ram Cleaner");
		Console.WriteLine(" - Version: 1.0.0");
		Console.WriteLine(" - Author: SimSool, Catsino");

		MemoryOptimizer optimizer = new MemoryOptimizer();

		Console.WriteLine("Starting optimization... Please wait.");
		var result = optimizer.Execute();
		Console.WriteLine("-----------------------------------------");
		Console.WriteLine($"[Result] Running with administrator privileges: {result.Elevated}");
		Console.WriteLine($"[Result] Memory cleanup successful: {result.Success}");
		Console.WriteLine($"[Result] Freed memory amount: {result.FreedMb} MB");
		Console.WriteLine("-----------------------------------------");

		Console.WriteLine("[Execution Log]");
		foreach (var log in result.Logs)
		{
			Console.WriteLine(log);
		}

		Console.WriteLine("\nPress any key to exit...");
		Console.ReadKey();
	}
}

public class MemoryOptimizer
{
	private static class NativeMethods
	{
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
		public struct LUID
		{
			public uint LowPart;
			public int HighPart;
		}

		[StructLayout(LayoutKind.Sequential)]
		public struct TOKEN_PRIVILEGES
		{
			public uint PrivilegeCount;
			public LUID Luid;
			public uint Attributes;
		}

		[StructLayout(LayoutKind.Sequential)]
		public struct SYSTEM_MEMORY_LIST_COMMAND
		{
			public uint Command;
		}

		[StructLayout(LayoutKind.Sequential)]
		public struct PERFORMANCE_INFORMATION
		{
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

		public static uint RunMemoryCommand(uint command)
		{
			SYSTEM_MEMORY_LIST_COMMAND cmd = new SYSTEM_MEMORY_LIST_COMMAND { Command = command };
			int size = Marshal.SizeOf(cmd);
			IntPtr ptr = Marshal.AllocHGlobal(size);
			try
			{
				Marshal.StructureToPtr(cmd, ptr, false);
				return NtSetSystemInformation(80, ptr, size);
			}
			finally
			{
				Marshal.FreeHGlobal(ptr);
			}
		}

		public static bool ClearFileCache()
		{
			return SetSystemFileCacheSize((IntPtr)(-1), (IntPtr)(-1), 0);
		}
	}

	public class MemorySnapshot
	{
		public ulong TotalRam { get; set; }
		public ulong UsedRam { get; set; }
		public ulong AvailableRam { get; set; }
		public ulong CachedRam { get; set; }
		public ulong? StandbyRam { get; set; }
		public ulong? ModifiedRam { get; set; }
		public ulong SystemCacheRam { get; set; }
	}

	public class ExecutionStep
	{
		public string StepName { get; set; }
		public bool Success { get; set; }
		public string Details { get; set; }
	}

	public class PrivilegeResult
	{
		public bool Success { get; set; }
		public string Details { get; set; }
	}

	public class OptimizationResult
	{
		public bool Success { get; set; }
		public bool Elevated { get; set; }
		public MemorySnapshot Before { get; set; }
		public MemorySnapshot After { get; set; }
		public int FreedMb { get; set; }
		public List<ExecutionStep> ExecutionSteps { get; set; } = new List<ExecutionStep>();
		public Dictionary<string, PrivilegeResult> Privileges { get; set; } = new Dictionary<string, PrivilegeResult>();
		public List<string> Logs { get; set; } = new List<string>();
	}

	public OptimizationResult Execute()
	{
		var result = new OptimizationResult();

		using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
		{
			WindowsPrincipal principal = new WindowsPrincipal(identity);
			result.Elevated = principal.IsInRole(WindowsBuiltInRole.Administrator);
		}

		void AddLog(string msg)
		{
			result.Logs.Add($"{DateTime.Now:HH:mm:ss.fff} {msg}");
		}

		void AddStep(string stepName, bool success, string details)
		{
			result.ExecutionSteps.Add(new ExecutionStep { StepName = stepName, Success = success, Details = details });
			AddLog($"[{stepName}] -> {details}");
		}

		try
		{
			result.Before = GetMemorySnapshot();
			AddLog("Successfully captured initial memory snapshot.");
		}
		catch (Exception ex)
		{
			AddLog($"Initial memory snapshot failed: {ex.Message}");
		}

		var profilePriv = EnablePrivilege("SeProfileSingleProcessPrivilege");
		var quotaPriv = EnablePrivilege("SeIncreaseQuotaPrivilege");
		result.Privileges.Add("SeProfileSingleProcessPrivilege", profilePriv);
		result.Privileges.Add("SeIncreaseQuotaPrivilege", quotaPriv);

		int workingSetClearedCount = 0;
		int workingSetFailedCount = 0;
		try
		{
			Process[] processList = Process.GetProcesses();
			foreach (var currentProcess in processList)
			{
				try
				{
					IntPtr processHandle = currentProcess.Handle;
					if (processHandle != IntPtr.Zero)
					{
						if (NativeMethods.EmptyWorkingSet(processHandle)) workingSetClearedCount++;
						else workingSetFailedCount++;
					}
				}
				catch
				{
					workingSetFailedCount++;
				}
				{
					currentProcess.Dispose();
				}
			}
			AddStep("EmptyProcessWorkingSets", true, $"cleared_processes={workingSetClearedCount}; skipped_or_failed={workingSetFailedCount}");
		}
		catch (Exception ex)
		{
			AddStep("EmptyProcessWorkingSets", false, ex.Message);
		}

		uint[] commands = { 2, 3, 4 };
		string[] commandNames = {
			"NtSetSystemInformation_MemoryEmptyWorkingSets",
			"NtSetSystemInformation_MemoryFlushModifiedList",
			"NtSetSystemInformation_MemoryPurgeStandbyList"
		};

		for (int i = 0; i < commands.Length; i++)
		{
			try
			{
				uint ntStatus = NativeMethods.RunMemoryCommand(commands[i]);
				AddStep(commandNames[i], ntStatus == 0, $"ntstatus=0x{ntStatus:X8} ({ntStatus})");
			}
			catch (Exception ex)
			{
				AddStep(commandNames[i], false, ex.Message);
			}
		}

		try
		{
			bool isCacheCleared = NativeMethods.ClearFileCache();
			int lastError = Marshal.GetLastWin32Error();
			string details = isCacheCleared ? "result=True; last_error=0" : $"result=False; last_error=0x{lastError:X8} ({lastError})";
			AddStep("SetSystemFileCacheSize", isCacheCleared, details);
		}
		catch (Exception ex)
		{
			AddStep("SetSystemFileCacheSize", false, ex.Message);
		}

		Thread.Sleep(1500);
		try
		{
			result.After = GetMemorySnapshot();
			AddLog("Successfully captured post-optimization memory snapshot.");
		}
		catch (Exception ex)
		{
			AddLog($"Post-optimization memory snapshot failed: {ex.Message}");
		}

		var purgeStep = result.ExecutionSteps.Find(s => s.StepName == "NtSetSystemInformation_MemoryPurgeStandbyList");
		result.Success = purgeStep != null && purgeStep.Success;

		if (result.Before != null && result.After != null)
		{
			long freedMemoryBytes = (long)result.Before.CachedRam - (long)result.After.CachedRam;
			if (freedMemoryBytes > 0)
			{
				result.FreedMb = (int)Math.Round((double)freedMemoryBytes / (1024 * 1024));
			}
		}

		return result;
	}

	private MemorySnapshot GetMemorySnapshot()
	{
		var perfInfo = new NativeMethods.PERFORMANCE_INFORMATION();
		perfInfo.cb = Marshal.SizeOf(typeof(NativeMethods.PERFORMANCE_INFORMATION));

		if (!NativeMethods.GetPerformanceInfo(out perfInfo, perfInfo.cb))
		{
			int err = Marshal.GetLastWin32Error();
			throw new Exception($"GetPerformanceInfo API call failed; last_error=0x{err:X8} ({err})");
		}

		ulong pageSize = (ulong)perfInfo.PageSize.ToUInt64();
		ulong totalPhysicalRam = (ulong)perfInfo.PhysicalTotal.ToUInt64() * pageSize;
		ulong availablePhysicalRam = (ulong)perfInfo.PhysicalAvailable.ToUInt64() * pageSize;
		ulong usedPhysicalRam = totalPhysicalRam > availablePhysicalRam ? totalPhysicalRam - availablePhysicalRam : 0;
		ulong systemCacheRam = (ulong)perfInfo.SystemCache.ToUInt64() * pageSize;

		ulong? standbyCore = GetPerfCounterBytes("Standby Cache Core Bytes");
		ulong? standbyNormal = GetPerfCounterBytes("Standby Cache Normal Priority Bytes");
		ulong? standbyReserve = GetPerfCounterBytes("Standby Cache Reserve Bytes");
		ulong? modifiedRam = GetPerfCounterBytes("Modified Page List Bytes");
		ulong? cacheBytes = GetPerfCounterBytes("Cache Bytes");

		ulong? standbyRam = null;
		if (standbyCore.HasValue || standbyNormal.HasValue || standbyReserve.HasValue)
		{
			standbyRam = (standbyCore ?? 0) + (standbyNormal ?? 0) + (standbyReserve ?? 0);
		}

		ulong cachedRam = systemCacheRam;
		if (standbyRam.HasValue && modifiedRam.HasValue)
		{
			cachedRam = standbyRam.Value + modifiedRam.Value;
		}
		else if (cacheBytes.HasValue)
		{
			cachedRam = cacheBytes.Value;
		}

		return new MemorySnapshot
		{
			TotalRam = totalPhysicalRam,
			UsedRam = usedPhysicalRam,
			AvailableRam = availablePhysicalRam,
			CachedRam = cachedRam,
			StandbyRam = standbyRam,
			ModifiedRam = modifiedRam,
			SystemCacheRam = systemCacheRam
		};
	}

	private ulong? GetPerfCounterBytes(string counterName)
	{
		try
		{
			using (var pc = new PerformanceCounter("Memory", counterName, true))
			{
				return (ulong)Math.Max(0, Math.Round(pc.NextValue()));
			}
		}
		catch
		{
			return null;
		}
	}

	private PrivilegeResult EnablePrivilege(string privilegeName)
	{
		uint TOKEN_QUERY = 0x0008;
		uint TOKEN_ADJUST_PRIVILEGES = 0x0020;
		uint SE_PRIVILEGE_ENABLED = 0x0002;

		IntPtr tokenHandle = IntPtr.Zero;
		bool isTokenOpened = NativeMethods.OpenProcessToken(NativeMethods.GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, out tokenHandle);

		if (!isTokenOpened)
		{
			int err = Marshal.GetLastWin32Error();
			return new PrivilegeResult { Success = false, Details = $"Failed to open process token; last_error=0x{err:X8} ({err})" };
		}

		try
		{
			var luid = new NativeMethods.LUID();
			if (!NativeMethods.LookupPrivilegeValue(null, privilegeName, out luid))
			{
				int err = Marshal.GetLastWin32Error();
				return new PrivilegeResult { Success = false, Details = $"Failed to lookup privilege value ({privilegeName}); last_error=0x{err:X8} ({err})" };
			}

			var tokenPrivileges = new NativeMethods.TOKEN_PRIVILEGES
			{
				PrivilegeCount = 1,
				Luid = luid,
				Attributes = SE_PRIVILEGE_ENABLED
			};

			bool isAdjusted = NativeMethods.AdjustTokenPrivileges(tokenHandle, false, ref tokenPrivileges, 0, IntPtr.Zero, IntPtr.Zero);
			int lastWin32Error = Marshal.GetLastWin32Error();

			return new PrivilegeResult
			{
				Success = isAdjusted && lastWin32Error == 0,
				Details = $"AdjustTokenPrivileges={isAdjusted}; last_error={lastWin32Error}"
			};
		}
		finally
		{
			if (tokenHandle != IntPtr.Zero) NativeMethods.CloseHandle(tokenHandle);
		}
	}
}