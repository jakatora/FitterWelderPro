$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$method = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function Await-Result($op,$type) {
  $task=$method.MakeGenericMethod($type).Invoke($null,@($op))
  $task.Wait()
  $task.Result
}
$engine=[Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if (!$engine) { throw 'No local OCR language installed' }
$file=Await-Result ([Windows.Storage.StorageFile]::GetFileFromPathAsync([IO.Path]::GetFullPath($env:FWP_PID_INPUT))) ([Windows.Storage.StorageFile])
$stream=Await-Result ($file.OpenAsync(0)) ([Windows.Storage.Streams.IRandomAccessStream])
try {
  $decoder=Await-Result ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
  $scale=[Math]::Min(2.25,[Windows.Media.Ocr.OcrEngine]::MaxImageDimension/[Math]::Max($decoder.PixelWidth,$decoder.PixelHeight))
  $passes=@()
  $best=-1
  $rotations = if ($env:FWP_PID_UPRIGHT -eq '1') { @(0) } else { @(0,3,1,2) }
  foreach($q in $rotations){
    $transform=New-Object Windows.Graphics.Imaging.BitmapTransform
    $transform.ScaledWidth=[uint32]($decoder.PixelWidth*$scale)
    $transform.ScaledHeight=[uint32]($decoder.PixelHeight*$scale)
    $transform.Rotation=$q
    $bitmap=Await-Result ($decoder.GetSoftwareBitmapAsync(87,0,$transform,0,0)) ([Windows.Graphics.Imaging.SoftwareBitmap])
    try {
      $result=Await-Result ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
      $lines=@(foreach($line in $result.Lines){
        if(!$line.Words.Count){continue}
        $left=1e6;$top=1e6;$right=0;$bottom=0
        foreach($word in $line.Words){
          $b=$word.BoundingRect
          $left=[Math]::Min($left,$b.X);$top=[Math]::Min($top,$b.Y)
          $right=[Math]::Max($right,$b.X+$b.Width);$bottom=[Math]::Max($bottom,$b.Y+$b.Height)
        }
        @{text=$line.Text;box=@(($left/$scale),($top/$scale),($right/$scale),($bottom/$scale))}
      })
      $score=($lines | Where-Object {$_.text -match '[A-Za-z]{3,}|\d[.-]\d{2}'}).Count + 5*($lines | Where-Object {$_.text -match 'DN\s*\d|[A-Z]{1,3}\d{1,3}-|temperatur|heizung'}).Count
      $passes+=@{turns=$q;notes=$lines}
      if($score -gt $best){$best=$score;$answer=@{turns=$q;notes=$lines}}
    } finally {$bitmap.Dispose()}
  }
  $answer['crosswise']=@(foreach($pass in $passes){
    if(([int]$pass.turns + [int]$answer.turns)%2 -eq 1){
      @{turns=$pass.turns;notes=@($pass.notes | Where-Object {$_.text -match '[a-zA-ZØ⌀]' -and $_.text -match '[0-9]'})}
    }
  })
  $answer | ConvertTo-Json -Depth 7 -Compress
} finally {$stream.Dispose()}
