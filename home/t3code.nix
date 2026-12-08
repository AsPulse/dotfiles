{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.aspulse.t3code;

  # nixpkgs の t3code はソースビルドで upstream に大きく遅れているため、release tarball
  # (Node SEA + ネイティブモジュール) を NixOS 向けに patchelf して使う。独自パッチを当てた
  # fork (AsPulse/t3code) の release を使う。形式は upstream の公式 release と同じ。
  t3code = pkgs.stdenv.mkDerivation (finalAttrs: {
    pname = "t3code";
    version = "0.1.15";

    # fork は同じ upstream 版でパッチを変えて作り直すとタグ末尾に -N を付ける。
    src = pkgs.fetchurl {
      url = "https://github.com/AsPulse/t3code/releases/download/aspulse-v${finalAttrs.version}/t3-${finalAttrs.version}-linux-x64.tar.gz";
      hash = "sha256-iWuMDddWZKYNAHu93qdRs7mJPPO6S/aG42u0wF7+Ok4=";
    };

    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [
      pkgs.stdenv.cc.cc.lib
      pkgs.vulkan-loader
    ];
    # musl 向けのネイティブモジュールも同梱されているが、glibc 環境では読み込まれない。
    autoPatchelfIgnoreMissingDeps = [ "libc.musl-x86_64.so.1" ];

    # strip は SEA に埋め込まれたアプリ本体を壊す。
    dontStrip = true;

    installPhase = ''
      runHook preInstall
      mkdir -p $out/libexec/t3code $out/bin
      cp -r . $out/libexec/t3code
      ln -s $out/libexec/t3code/t3 $out/bin/t3
      runHook postInstall
    '';

    meta.platforms = [ "x86_64-linux" ];
  });

  # 1Password の passkey で preview 用ブラウザのタブにログインするための拡張。Chrome ウェブストアの
  # CRX を、T3 が未パッケージの拡張として読み込める形に整える。
  onePasswordExtension =
    let
      version = "8.12.46.29";
    in
    pkgs.runCommand "1password-browser-extension-${version}"
      {
        # 版ごとの配布先は、次の URL の転送先 (Location) として得られる。
        # https://clients2.google.com/service/update2/crx?response=redirect&acceptformat=crx2,crx3&prodversion=<Chrome の版>&x=id%3Daeblfdkhhhdcdjpifhhbdiojplfjncoa%26installsource%3Dondemand%26uc
        src = pkgs.fetchurl {
          name = "1password-${version}.crx";
          url = "https://clients2.googleusercontent.com/crx/blobs/ARGaeZIiBn-s__M02JsFpyNGVAUPsJDTQrju0CZYvjSHLSo-x21EnGZto8V6Ov99mgCE_fqOZEhRbKiy06XGfaC3q9wdoTKkpSblrA8VC4-wI5G-QmWgNmvfWDaPh69lSRUHAMZSmuUtvL4_jALhKwdEfCtySIXslCT6Nw/AEBLFDKHHHDCDJPIFHHBDIOJPLFJNCOA_8_12_46_29.crx";
          hash = "sha256-AKr4WNxhLiYW2cOlZ8bs76kbM0Fbx0OIAolNjD6pFmI=";
        };
        nativeBuildInputs = [
          pkgs.unzip
          pkgs.jq
        ];
        # 拡張 ID は公開鍵から決まる。CRX の署名ヘッダーにある公開鍵を manifest に入れ、ストア版と
        # 同じ ID (aeblfdkhhhdcdjpifhhbdiojplfjncoa) にする。
        key = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAnHpaUll4uWujpAdbIXOQY2WE6hk8PllsYsnoUaj5qHXwv4IB6A9pONqGaTL2KL20u6E6XVhncY6Ae6SQSBQqiIkgjPsiG0NDNsDlju/kzBnfimKFC/bpzOrqFqbhswQHifnet5uHlpG97whTzLO3ka0M5aqB9V9mD/0qVXvNgAVVnSTULH254YqpeCcAhmsKiFZSL6OrOZmCp8kZ/OeOUK9iYWYylL7VcOXVrZf10EPrlaCNXzVk7K35dPuQ7svhA0Pgju3kngB4RLa5Iojhw3IT+B5+m8pisjOSd1oKMrRmhGs7rDhF5IEtAiVxqVp7uOOMPQj3vrbMDAzf7vqLtQIDAQAB";
      }
      ''
        # CRX は zip の前に署名ヘッダーが付いており、unzip は警告として終了コード 1 を返す。
        unzip -q $src -d $out || [ $? -eq 1 ]
        jq --arg key "$key" '.key = $key' $out/manifest.json > manifest.json
        mv manifest.json $out/manifest.json
      '';

  # Chrome は未パッケージの拡張のディレクトリに、ルールセットの索引 (_metadata) を書き込む。
  # 読み取り専用のストアでは読み込みに失敗するため、サービスの起動のたびに書き込める場所へ写す。
  prepareExtensions = pkgs.writeShellScript "t3code-prepare-extensions" ''
    ${lib.getExe' pkgs.coreutils "rm"} -rf "$CACHE_DIRECTORY/1password-extension"
    ${lib.getExe' pkgs.coreutils "cp"} -r --no-preserve=mode ${onePasswordExtension} "$CACHE_DIRECTORY/1password-extension"
  '';

  # Device パネルでエミュレーターを動かすためだけの SDK。アプリのビルドには t3code-meta の
  # devShells.android の SDK を使うので、build-tools や NDK は入れない。
  androidSdk =
    ((pkgs.androidenv.override { licenseAccepted = true; }).composeAndroidPackages {
      platformVersions = [ "36" ];
      buildToolsVersions = [ ];
      toolsVersion = null;
      includeCmake = false;
      includeEmulator = true;
      includeSystemImages = true;
      systemImageTypes = [ "google_apis" ];
      abiVersions = [ "x86_64" ];
    }).androidsdk;

  # T3 は cmdline-tools/latest/bin/avdmanager の有無で Command-line Tools を判定するが、androidenv は
  # cmdline-tools/<版>/ に置く。中身はそのままリンクし、latest だけ足した SDK ルートを作る。
  androidSdkRoot = pkgs.runCommand "t3code-android-sdk" { } ''
    mkdir -p $out/cmdline-tools
    for entry in ${androidSdk}/libexec/android-sdk/*; do
      [ "$(basename "$entry")" = cmdline-tools ] || ln -s "$entry" $out/
    done
    ln -s ${androidSdk}/libexec/android-sdk/cmdline-tools/* $out/cmdline-tools/latest
  '';

  androidAvdName = "Pixel_9_API_36";
  avdmanagerPath = lib.makeBinPath [
    pkgs.which
    pkgs.gawk
  ];
in
{
  options.aspulse.t3code = {
    enable = lib.mkEnableOption ''
      T3 Code サーバーを systemd user service として常駐させるか。NixOS 側の
      desktop/t3code.nix もこの値を読んで tailnet への公開を張る
    '';

    port = lib.mkOption {
      type = lib.types.port;
      default = 3773;
      description = "T3 Code が 127.0.0.1 で listen する port。";
    };

    android.enable = lib.mkOption {
      type = lib.types.bool;
      default = cfg.enable;
      description = ''
        Device パネルで Android エミュレーターを使えるようにするか。T3 が標準の場所として探す
        ~/Android/Sdk に SDK を置き、AVD が無ければ作る。
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ t3code ];

    home.file."Android/Sdk" = lib.mkIf cfg.android.enable { source = androidSdkRoot; };

    # AVD は emulator が書き込むので store には置けない。既にあれば触らない。
    home.activation.createT3codeAndroidAvd = lib.mkIf cfg.android.enable (
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        avd="$HOME/.android/avd/${androidAvdName}.avd"
        if [ ! -e "$avd" ]; then
          # avdmanager は java を which で探し、Java の版を awk で読むが、activation の PATH にはどちらも無い。
          # 失敗しても他の activation は止めない。
          if echo no | PATH="${avdmanagerPath}:$PATH" run ${androidSdkRoot}/cmdline-tools/latest/bin/avdmanager --silent create avd \
            --name ${androidAvdName} --device pixel_9 \
            --package 'system-images;android-36;google_apis;x86_64'; then
            # avdmanager は Android Studio と違い物理キーボードを無効にするため、パネルから文字を打てない。
            run sed -i 's/^hw\.keyboard=.*/hw.keyboard=yes/' "$avd/config.ini"
          else
            warnEcho "Android エミュレーター用の AVD ${androidAvdName} を作れませんでした"
          fi
        fi
      ''
    );

    # 公式の `t3 service install` は自前で unit を書き、`t3 update` で自身を差し替えるため使わない。
    systemd.user.services.t3code = {
      Unit = {
        Description = "T3 Code server";
        # 再起動すると配下で動いているエージェントがすべて止まるため、switch では差し替えだけにして
        # 再起動は手動で行う。
        X-RestartIfChanged = false;
      };
      Service = {
        WorkingDirectory = config.home.homeDirectory;
        Environment = [
          # user unit にはログインシェルの PATH が無く、エージェント CLI (claude, codex) や git を見つけられない。
          "PATH=/etc/profiles/per-user/${config.home.username}/bin:${config.home.homeDirectory}/.nix-profile/bin:/run/current-system/sw/bin:/run/wrappers/bin"
          # 前者は PostHog への製品分析と relay tracing、後者は OTLP の送信を止める。
          "T3CODE_TELEMETRY_ENABLED=false"
          "T3CODE_OTEL_SDK_DISABLED=true"
          # どちらも fork の carry/server-browser-extensions が足した設定。T3 が自前で落とす
          # chrome-headless-shell は Google のログインに弾かれ、拡張にも対応していないため、普通の
          # Chrome を Chrome 本体の headless で動かす。
          "T3CODE_SERVER_BROWSER_EXECUTABLE=${lib.getExe pkgs.google-chrome}"
          "T3CODE_SERVER_BROWSER_EXTENSIONS=%C/t3code/1password-extension"
        ];
        CacheDirectory = "t3code";
        ExecStartPre = "${prepareExtensions}";
        ExecStart = "${t3code}/bin/t3 serve --host 127.0.0.1 --port ${toString cfg.port} --no-browser";
        KillMode = "mixed";
        Restart = "always";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
