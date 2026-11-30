$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Data.Pdf.PdfDocument,Windows.Data.Pdf,ContentType=WindowsRuntime]
$null = [Windows.Data.Pdf.PdfPageRenderOptions,Windows.Data.Pdf,ContentType=WindowsRuntime]
$null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapEncoder,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
$methods = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
  $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1
}
$valueTask = $methods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
$actionTask = $methods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' } | Select-Object -First 1
function Await-Value($operation, $type) {
  $task = $valueTask.MakeGenericMethod($type).Invoke($null, @($operation))
  $task.Wait()
  return $task.Result
}
$file = Await-Value ([Windows.Storage.StorageFile]::GetFileFromPathAsync([IO.Path]::GetFullPath($env:FWP_PID_INPUT))) ([Windows.Storage.StorageFile])
$document = Await-Value ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
$index = [int]$env:FWP_PID_PAGE
$limit = [int]$env:FWP_PID_EDGE
if ($index -lt 0 -or $index -ge $document.PageCount -or $limit -lt 1 -or $limit -gt 3400) { throw 'Invalid page or render size' }
$page = $document.GetPage([uint32]$index)
try {
  $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
  $k = $limit / [Math]::Max($page.Size.Width, $page.Size.Height)
  $options.DestinationWidth = [uint32][Math]::Max(1,[Math]::Round($k * $page.Size.Width))
  $options.DestinationHeight = [uint32][Math]::Max(1,[Math]::Round($k * $page.Size.Height))
  $options.BitmapEncoderId = [Windows.Graphics.Imaging.BitmapEncoder]::PngEncoderId
  $target = Await-Value ([Windows.Storage.StorageFile]::GetFileFromPathAsync([IO.Path]::GetFullPath($env:FWP_PID_OUTPUT))) ([Windows.Storage.StorageFile])
  $stream = Await-Value ($target.OpenAsync(1)) ([Windows.Storage.Streams.IRandomAccessStream])
  try {
    $task = $actionTask.Invoke($null, @($page.RenderToStreamAsync($stream, $options)))
    $task.Wait()
  } finally { $stream.Dispose() }
  @{ count = [int]$document.PageCount } | ConvertTo-Json -Compress
} finally { $page.Dispose() }
