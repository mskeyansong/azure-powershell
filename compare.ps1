# Shows every line of the reports that the base doesn't have, and every one that is gone. Fails if there is one, or if an analyzer that
# ran by hand found something. Only the map of the DLLs may differ: it has the version of the SDK and what it needs.
$page = [Collections.Generic.List[string]]::new()
$bad = $false
function Rows($Name, $File) {
    $path = "results/checks-$Name/$File"
    if (Test-Path $path) { Get-Content $path | ForEach-Object { ($_ -replace 'warning MSB3026.*', 'MSB3026').TrimEnd() } | Where-Object { $_ -and $_ -notmatch '^MSB3026$|Time Elapsed|elapsed' } }
}
foreach ($name in 'base', 'move', 'all50') {
    $page.Add("### $name"); $page.Add('```')
    $summary = @(Get-Content "results/checks-$name/summary.txt" -ErrorAction Ignore)
    foreach ($line in $summary) { $page.Add($line) }
    if ("$($summary | Select-Object -Last 1)" -notlike 'done*') { $page.Add('NOT FINISHED'); $bad = $true }
    if ("$($summary -match '^BY HAND')" -notmatch '^BY HAND: exit( [a-z-]+ 0,?)+$') { $page.Add('AN ANALYZER FOUND SOMETHING'); $bad = $true }
    $names = foreach ($n in 'base', $name) { Get-ChildItem "results/checks-$n" -Recurse -File -ErrorAction Ignore | ForEach-Object { [IO.Path]::GetRelativePath("$PWD/results/checks-$n", $_.FullName) } }
    foreach ($file in $names | Where-Object { $_ -notmatch '^(summary|build|help|analysis|by-hand)\.txt$' } | Sort-Object -Unique) {
        $base = @(Rows base $file); $here = @(Rows $name $file)
        $diff = @(Compare-Object $base $here)
        $page.Add("${file}: base $($base.Count) lines, here $($here.Count), different $($diff.Count)")
        if ($diff -and (Split-Path $file -Leaf) -ne 'DependencyMap.csv') { $page.Add('  NOT EXPECTED'); $bad = $true }
        foreach ($d in $diff | Select-Object -First 40) { $page.Add("    $(if ($d.SideIndicator -eq '=>') { 'NEW ' } else { 'GONE' }) $("$($d.InputObject)".Substring(0, [Math]::Min(600, "$($d.InputObject)".Length)))") }
    }
    $page.Add('```'); $page.Add('')
}
$page | Tee-Object comparison.md
if ($env:GITHUB_STEP_SUMMARY) { $page | Add-Content $env:GITHUB_STEP_SUMMARY }
if ($bad) { exit 1 }
