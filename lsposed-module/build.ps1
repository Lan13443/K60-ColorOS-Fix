$ErrorActionPreference = "Stop"
$proj = $PSScriptRoot
$jdk = if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME "bin" } else { "D:\AndroidDev\jdk17\bin" }
$sdkRoot = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { "D:\AndroidDev\sdk" }`n$bt = Join-Path $sdkRoot "build-tools\35.0.0"
$androidJar = Join-Path $sdkRoot "platforms\android-35\android.jar"
$keystore = if ($env:KEYSTORE_PATH) { $env:KEYSTORE_PATH } else { Join-Path $HOME ".android\debug.keystore" }

Push-Location $proj
try {
    if (Test-Path "build") { Remove-Item -Recurse -Force "build" }
    New-Item -ItemType Directory -Path "build\stubs_cls","build\app_cls","build\dex","build\res_flat" | Out-Null

    # 1. Compile Xposed compileOnly stubs
    $stubFiles = Get-ChildItem "stubs" -Recurse -Filter "*.java" | ForEach-Object { $_.FullName.Substring($proj.Length + 1) }
    & "$jdk\javac.exe" -Xlint:-options -source 11 -target 11 -cp $androidJar -d "build\stubs_cls" $stubFiles
    if ($LASTEXITCODE -ne 0) { throw "stub javac failed" }

    # 2. Compile MainHook against android.jar + stubs
    $srcFiles = Get-ChildItem "src" -Recurse -Filter "*.java" | ForEach-Object { $_.FullName.Substring($proj.Length + 1) }
    & "$jdk\javac.exe" -Xlint:-options -source 11 -target 11 -cp "$androidJar;build\stubs_cls" -d "build\app_cls" $srcFiles
    if ($LASTEXITCODE -ne 0) { throw "src javac failed" }

    # 3. Dex app classes ONLY (never include Xposed stubs in DEX)
    $classFiles = Get-ChildItem "build\app_cls" -Recurse -Filter "*.class" | ForEach-Object { $_.FullName.Substring($proj.Length + 1) }
    & "$jdk\java.exe" -cp "$bt\lib\d8.jar" com.android.tools.r8.D8 --min-api 31 --lib $androidJar --output "build\dex" $classFiles
    if ($LASTEXITCODE -ne 0) { throw "d8 failed" }

    # 4. Compile & link resources + AndroidManifest + assets with aapt2 (relative paths avoid Unicode CWD bug)
    & "$bt\aapt2.exe" compile --dir "res" -o "build\res_flat\res.zip"
    if ($LASTEXITCODE -ne 0) { throw "aapt2 compile failed" }

    & "$bt\aapt2.exe" link -o "build\unaligned.apk" -I $androidJar --manifest "AndroidManifest.xml" -A "assets" "build\res_flat\res.zip" --min-sdk-version 31 --target-sdk-version 35
    if ($LASTEXITCODE -ne 0) { throw "aapt2 link failed" }

    # 5. Add classes.dex into APK zip
    Push-Location "build\dex"
    & "$jdk\jar.exe" -uf "..\unaligned.apk" "classes.dex"
    Pop-Location
    if ($LASTEXITCODE -ne 0) { throw "jar add dex failed" }

    # 6. Align & sign APK
    & "$bt\zipalign.exe" -f -p 4 "build\unaligned.apk" "build\aligned.apk"
    if ($LASTEXITCODE -ne 0) { throw "zipalign failed" }

    & "$jdk\java.exe" -jar "$bt\lib\apksigner.jar" sign --ks $keystore --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey --out "build\k60_coloros_fix.apk" "build\aligned.apk"
    if ($LASTEXITCODE -ne 0) { throw "apksigner failed" }

    & "$jdk\java.exe" -jar "$bt\lib\apksigner.jar" verify --print-certs "build\k60_coloros_fix.apk"
    Write-Host "=== APK ENTRIES ==="
    & "$jdk\jar.exe" -tf "build\k60_coloros_fix.apk"
    Write-Host "=== MANIFEST ==="
    & "$bt\aapt2.exe" dump xmltree "build\k60_coloros_fix.apk" --file AndroidManifest.xml
    Get-Item "build\k60_coloros_fix.apk" | Format-List Name, Length
} finally {
    Pop-Location
}
