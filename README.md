# Talon Log Reporting

A Windows PowerShell utility for producing local HTML diagnostic reports from the Talon Voice log.

The report is intended to make recurring Talon errors easier to investigate by grouping repeated messages, retaining nearby log context, and identifying likely source locations where the log provides enough evidence.

## Features

- Reads new entries from the Talon log incrementally, using a saved byte offset.
- Groups repeated error and warning messages and reports occurrence counts.
- Captures surrounding log lines for each occurrence, with expandable examples.
- Excludes warnings that explicitly mention swearing, profanity, profane language, or cursing.
- Attempts to classify source paths found in the captured context, including:
  - the `talon_my_stuff` repository;
  - Talon's runtime/core;
  - installed Python packages or dependencies;
  - other local Git repositories;
  - unknown or unresolved sources.
- Generates a local HTML report.
- Retains reports for 60 days.
- Can be run manually or by Windows Task Scheduler.

> Source attribution is heuristic. A stack frame inside Talon's runtime does not, by itself, prove that Talon core caused the error. A custom command can trigger an exception that is subsequently reported by Talon's runtime. Treat the classification as an investigative clue, not a definitive diagnosis.

## Requirements

- Windows 10 or Windows 11.
- Windows PowerShell 5.1 or PowerShell 7+.
- Talon Voice installed.
- The Talon log available at:
  `%APPDATA%\talon\talon.log`
- Windows Task Scheduler cmdlets (included with Windows).

## Project layout

```text
talon-log-reporting/
├── src/
│   └── TalonLogReport.ps1
├── tests/
└── README.md
```

The script path above is the intended project entry point. If the script has a different name or location in the current checkout, update the commands below accordingly.

## Install or update the scheduled task

Open PowerShell in the repository root and run:

```powershell
Unblock-File .\src\TalonLogReport.ps1
.\src\TalonLogReport.ps1 -Install
```

The installer registers or replaces the **Talon Daily Log Report** scheduled task to run daily at **7:30 AM**.

The task should point to the script inside this repository, rather than a copy in Downloads. After installation, verify its action and schedule:

```powershell
Get-ScheduledTask -TaskName "Talon Daily Log Report" |
    Select-Object -ExpandProperty Actions

Get-ScheduledTaskInfo -TaskName "Talon Daily Log Report" |
    Format-List LastRunTime, LastTaskResult, NextRunTime
```

## Run a report manually

From the repository root:

```powershell
.\src\TalonLogReport.ps1 -RunNow
```

If the script treats a normal invocation as a report run, this also works:

```powershell
.\src\TalonLogReport.ps1
```

## Report and state locations

Runtime data is stored outside the Git repository:

- State / incremental read offset: `%LOCALAPPDATA%\TalonLogMonitor\state.json`
- HTML reports: `%LOCALAPPDATA%\TalonLogMonitor\Reports`

The state file tracks the last processed log position. Preserve it when updating the project if you want the monitor to continue from its previous position instead of treating the log as a new input.

Reports older than 60 days are removed by the reporting script.

## Error grouping and context

Repeated matching messages are grouped into one report entry with an occurrence count. Each group can include expandable examples showing the surrounding log lines.

Context is important because the line that Talon marks as an error may only identify where an exception was handled. The preceding and following lines may contain the original exception, callback information, Python traceback, or the custom-command file path needed to diagnose the cause.

## Source attribution

The report examines file paths present in captured log context. Depending on the paths available, it may identify the custom-command repository, Talon's runtime, an installed dependency, another local repository, or an unknown source.

For reliable attribution, include the complete traceback and surrounding lines in the report. If no source path is present, the report should say that the source is unknown rather than infer a repository from the error text alone.

## Troubleshooting

### The scheduled task reports Access is denied

Check whether the PowerShell session has sufficient permissions to register or update the task. Then inspect the existing task:

```powershell
Get-ScheduledTask -TaskName "Talon Daily Log Report"
Get-ScheduledTaskInfo -TaskName "Talon Daily Log Report"
```

### The task runs but no notification appears

Windows notifications can be suppressed by Focus Assist / Do not disturb, notification settings, or whether the task is running in an interactive user session. Check the HTML report folder directly.

### The report says the source is unknown

The captured log context may not contain a file path or traceback frame. Increase the context window or inspect the original Talon log around the timestamp.

## Development notes

- Keep generated HTML reports, log files, state files, and credentials out of source control.
- Test changes against a copy of a Talon log before changing the production scheduled task.
- Preserve the existing state file when deploying updates unless intentionally resetting the incremental read position.
- Do not treat a Talon runtime stack frame as proof that the fault originated in Talon core.

## License

Add a license file if you intend to publish or distribute this project. No license is specified by this README.
