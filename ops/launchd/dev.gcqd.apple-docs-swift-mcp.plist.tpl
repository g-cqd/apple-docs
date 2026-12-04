<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.gcqd.apple-docs-swift-mcp</string>
  <key>ProgramArguments</key>
  <array>
    <string>__BIN_PATH__</string>
    <string>mcp</string>
    <string>serve</string>
    <string>--host</string>
    <string>127.0.0.1</string>
    <string>--port</string>
    <string>3133</string>
    <string>--db</string>
    <string>__DB_PATH__</string>
    <string>--allow-origin</string>
    <string>__ALLOW_ORIGIN__</string>
    <string>--trust-cloudflare-ip</string>
    <string>--rate-limit</string>
    <string>0</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>5</integer>
  <key>StandardOutPath</key>
  <string>__LOG_DIR__/mcp.log</string>
  <key>StandardErrorPath</key>
  <string>__LOG_DIR__/mcp.log</string>
</dict>
</plist>
