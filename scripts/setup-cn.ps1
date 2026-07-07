param(
  [switch]$CpuOnly
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Venv = Join-Path $Root ".venv"
$Python = Join-Path $Venv "Scripts\python.exe"
$PipIndex = "https://pypi.tuna.tsinghua.edu.cn/simple"
$TorchCu126 = "https://mirrors.aliyun.com/pytorch-wheels/cu126/torch-2.11.0%2Bcu126-cp311-cp311-win_amd64.whl"
$LocalTorchWheel = Join-Path $Root "work\wheels\torch-2.11.0+cu126-cp311-cp311-win_amd64.whl"
$ModelDir = Join-Path $Root "models\huggingface\Qwen3-ASR-0.6B"

$script:StagePercent = 0

function Step($Message, $Percent) {
  $script:StagePercent = $Percent
  Write-Progress -Activity "Preparing runtime environment" -Status $Message -PercentComplete $Percent
  Write-Host ""
  Write-Host ("[{0,3}%] ==> {1}" -f $Percent, $Message) -ForegroundColor Cyan
}

function Warn($Message) {
  Write-Host "!! $Message" -ForegroundColor Yellow
}

function Format-Size($Bytes) {
  if ($Bytes -ge 1GB) {
    return "{0:N2} GB" -f ($Bytes / 1GB)
  }
  if ($Bytes -ge 1MB) {
    return "{0:N1} MB" -f ($Bytes / 1MB)
  }
  if ($Bytes -ge 1KB) {
    return "{0:N1} KB" -f ($Bytes / 1KB)
  }
  return "$Bytes B"
}

function Download-FileWithProgress($Url, $Destination, $Label) {
  $directory = Split-Path -Parent $Destination
  New-Item -ItemType Directory -Force -Path $directory | Out-Null
  $partial = "$Destination.download"

  if (Test-Path $partial) {
    Remove-Item -Force $partial
  }

  $request = [System.Net.HttpWebRequest]::Create($Url)
  $request.UserAgent = "Ether-vs setup"
  $request.Timeout = 30000
  $request.ReadWriteTimeout = 30000

  $response = $request.GetResponse()
  try {
    $total = [int64]$response.ContentLength
    $inputStream = $response.GetResponseStream()
    $outputStream = [System.IO.File]::Open($partial, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)

    try {
      $buffer = New-Object byte[] 1048576
      $downloaded = [int64]0
      $lastPrintedPercent = -1

      while (($read = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $outputStream.Write($buffer, 0, $read)
        $downloaded += $read

        if ($total -gt 0) {
          $downloadPercent = [int][Math]::Floor(($downloaded * 100) / $total)
          $overallPercent = [int][Math]::Min(94, $script:StagePercent + [Math]::Floor($downloadPercent / 5))
          $status = "{0}% ({1} / {2})" -f $downloadPercent, (Format-Size $downloaded), (Format-Size $total)
          Write-Progress -Activity $Label -Status $status -PercentComplete $downloadPercent
          Write-Progress -Id 2 -Activity "Preparing runtime environment" -Status $Label -PercentComplete $overallPercent

          if ($downloadPercent -ge ($lastPrintedPercent + 5)) {
            Write-Host ("Download progress: {0}% ({1} / {2})" -f $downloadPercent, (Format-Size $downloaded), (Format-Size $total))
            $lastPrintedPercent = $downloadPercent
          }
        } else {
          Write-Progress -Activity $Label -Status ("Downloaded {0}" -f (Format-Size $downloaded))
        }
      }
    } finally {
      $outputStream.Dispose()
      $inputStream.Dispose()
    }
  } finally {
    $response.Dispose()
  }

  Move-Item -Force $partial $Destination
  Write-Progress -Activity $Label -Completed
  Write-Host ("Download complete: {0}" -f $Destination)
}

function Find-Python311 {
  $candidates = @(
    @("py", "-3.11"),
    @("python", "")
  )
  foreach ($candidate in $candidates) {
    try {
      $cmd = $candidate[0]
      $arg = $candidate[1]
      if ($arg) {
        $version = & $cmd $arg -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')"
      } else {
        $version = & $cmd -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')"
      }
      if ($version.Trim() -eq "3.11") {
        return $candidate
      }
    } catch {
    }
  }
  throw "Python 3.11 was not found. Please install Python 3.11 first."
}

Set-Location $Root

Step "Checking base tools" 5
try {
  $nodeVersion = node -v
  Write-Host "Node: $nodeVersion"
} catch {
  throw "Node.js was not found. Please install Node.js 20+ first."
}

try {
  $ffmpegVersion = ffmpeg -version | Select-Object -First 1
  Write-Host $ffmpegVersion
} catch {
  Warn "ffmpeg was not found. Transcription needs ffmpeg. Please install it before using the app."
}

Step "Checking Python virtual environment" 12
if (!(Test-Path $Python)) {
  Write-Host "Python virtual environment is missing; creating it now."
  $py = Find-Python311
  if ($py[1]) {
    & $py[0] $py[1] -m venv $Venv
  } else {
    & $py[0] -m venv $Venv
  }
}

Step "Upgrading pip" 22
& $Python -m pip install -U pip -i $PipIndex --timeout 120 --retries 5

Step "Installing Python packages from Tsinghua mirror" 35
& $Python -m pip install `
  -i $PipIndex `
  --timeout 300 --retries 5 `
  "transformers==4.57.6" `
  "accelerate==1.12.0" `
  "huggingface_hub" `
  "safetensors" `
  "tokenizers" `
  "librosa" `
  "soundfile" `
  "numpy" `
  "scipy" `
  "aiohttp>=3.9" `
  "fake-useragent>=1.5" `
  "lxml>=5.0" `
  "parsel>=1.9" `
  "httpx>=0.27" `
  "jmespath>=1.0" `
  "pyyaml>=6.0"

Step "Installing qwen-asr" 55
& $Python -m pip install `
  -i $PipIndex `
  --timeout 300 --retries 5 `
  --no-deps `
  "qwen-asr==0.0.6"

if ($CpuOnly) {
  Step "Installing CPU torch" 68
  & $Python -m pip install -U torch -i $PipIndex --timeout 300 --retries 5
} else {
  Step "Installing CUDA torch" 68
  if (Test-Path $LocalTorchWheel) {
    & $Python -m pip install --ignore-installed --no-deps --no-cache-dir $LocalTorchWheel
  } else {
    try {
      Download-FileWithProgress $TorchCu126 $LocalTorchWheel "Downloading CUDA torch wheel"
      & $Python -m pip install --ignore-installed --no-deps --no-cache-dir $LocalTorchWheel
    } catch {
      Warn "CUDA torch installation failed. Falling back to CPU torch."
      & $Python -m pip install -U torch -i $PipIndex --timeout 300 --retries 5
    }
  }
}

Step "Downloading Qwen3-ASR 0.6B model" 86
if (!(Test-Path (Join-Path $ModelDir "model.safetensors"))) {
  New-Item -ItemType Directory -Force -Path $ModelDir | Out-Null
  try {
    & $Python -m pip install -i $PipIndex --timeout 300 --retries 5 "modelscope"
    & $Python -m modelscope download --model Qwen/Qwen3-ASR-0.6B --local_dir $ModelDir
  } catch {
    Warn "ModelScope download failed. Trying HuggingFace mirror."
    $env:HF_ENDPOINT = "https://hf-mirror.com"
    & $Python -m huggingface_hub.commands.huggingface_cli download Qwen/Qwen3-ASR-0.6B --local-dir $ModelDir
  }
} else {
  Write-Host "Model already exists: $ModelDir"
}

Step "Verifying runtime" 96
& $Python -c "import torch; print('torch', torch.__version__); print('cuda', torch.cuda.is_available()); print(torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'CPU mode')"

Write-Progress -Activity "Preparing runtime environment" -Completed
Write-Host ""
Write-Host "[100%] Setup complete. Run 启动.bat to open the app." -ForegroundColor Green
