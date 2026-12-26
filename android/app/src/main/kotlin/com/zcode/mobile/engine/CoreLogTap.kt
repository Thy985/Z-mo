package com.zcode.mobile.engine

import java.io.File

/**
 * Core 日志采集（诊断用）。
 *
 * 官方 Supervisor fork Core 时用的是 `stdio: ["ignore","ignore","ignore","ipc"]`，Core 的
 * stdout/stderr 被直接丢弃——所以真机上 Core 崩了只能看到 `core exited code=1`，没有任何原因。
 * 这里用一个 `NODE_OPTIONS=--require` 预载脚本（`.cjs`），在 Core 进程内：
 * 1. 把 stdout/stderr 同时写进 `<serverRoot>/run/core.log`；
 * 2. 记录 uncaughtException / unhandledRejection / exit code；
 * 3. 落一份 guest 侧环境审计（node/arch/uid/cwd/关键 env/关键路径 mode），用来和宿主验证对比。
 *
 * 宿主侧随后 tail 这个文件写进 logcat（tag ZmoEngine），并在失败时导出到外部目录供 adb 拉取。
 */
internal object CoreLogTap {
    const val LOG_NAME = "core.log"
    const val SHIM_NAME = "core-tap.cjs"

    fun logFile(serverRoot: File): File = File(File(serverRoot, "run"), LOG_NAME)

    /** 写入预载脚本并清空上一次的日志，返回日志文件。 */
    fun prepare(serverRoot: File): File {
        val runDir = File(serverRoot, "run").apply { mkdirs() }
        val shim = File(runDir, SHIM_NAME)
        shim.writeText(SHIM)
        val log = File(runDir, LOG_NAME)
        log.delete()
        log.writeText("")
        return log
    }

    // 注意：Kotlin 原始字符串不处理转义、但会处理 $，所以脚本里一律不用 $ 与模板字符串。
    private val SHIM = """
"use strict";
// 由 ZmoEngine 在启动前生成：把本进程 stdout/stderr 落盘 + 记录环境审计。
try {
  var fs = require("fs");
  var os = require("os");
  var path = require("path");
  var logPath = process.env.ZMO_CORE_LOG || path.join(process.cwd(), "zmo-core.log");
  var entry = String(process.argv[1] || "");
  var role = entry.indexOf("server-core.js") >= 0 ? "core" : "supervisor";
  var originalWrite = { stdout: process.stdout.write.bind(process.stdout), stderr: process.stderr.write.bind(process.stderr) };

  function append(line) {
    try { fs.appendFileSync(logPath, line + "\n"); } catch (e) { /* 落盘失败不能影响进程 */ }
  }
  function describe(target) {
    try {
      var st = fs.statSync(target);
      return target + " mode=" + (st.mode & 4095).toString(8) + " size=" + st.size;
    } catch (e) {
      return target + " MISSING(" + (e && e.code ? e.code : String(e)) + ")";
    }
  }
  function installTee(name) {
    process[name].write = function (chunk, encoding, callback) {
      try {
        var text = typeof chunk === "string" ? chunk : Buffer.from(chunk).toString("utf8");
        if (text) {
          var trimmed = text.charAt(text.length - 1) === "\n" ? text.slice(0, -1) : text;
          if (trimmed) append("[" + name + "][" + role + " " + process.pid + "] " + trimmed);
        }
      } catch (e) { /* 忽略 */ }
      return originalWrite[name](chunk, encoding, callback);
    };
  }

  append("[tap] start pid=" + process.pid + " role=" + role + " node=" + process.version + " arch=" + process.arch + " platform=" + process.platform);
  append("[tap] argv=" + JSON.stringify(process.argv.slice(0, 3)));
  append("[tap] cwd=" + process.cwd() + " uid=" + (typeof process.getuid === "function" ? process.getuid() : "n/a") + " gid=" + (typeof process.getgid === "function" ? process.getgid() : "n/a"));
  var keys = ["HOME", "PATH", "TMPDIR", "NODE_OPTIONS", "ZCODE_DATA_BASE_DIR", "ZCODE_SERVER_ROOT", "ZCODE_SERVER_RUNTIME_ROOT", "ZCODE_SERVER_SKIP_SERVICE_REGISTRATION", "ZCODE_CREDENTIAL_SECRET_FILE", "ZCODE_SERVER_RELEASE_ID"];
  var env = {};
  for (var i = 0; i < keys.length; i++) { env[keys[i]] = process.env[keys[i]] === undefined ? null : process.env[keys[i]]; }
  append("[tap] env=" + JSON.stringify(env));
  var probes = ["/proc/self/status", "/dev/null", "/dev/urandom", "/tmp", "/usr/bin/env"];
  for (var j = 0; j < probes.length; j++) { append("[tap] probe " + describe(probes[j])); }
  var root = process.env.ZCODE_SERVER_ROOT || "";
  if (root) {
    var relatives = ["current.json", "install.json", ".zcode/v2/credential-secret", "run/status.json", "run/control.sock"];
    for (var k = 0; k < relatives.length; k++) { append("[tap] probe " + describe(path.join(root, relatives[k]))); }
  }
  try {
    fs.accessSync(os.tmpdir(), fs.constants.W_OK);
    append("[tap] tmpdir writable " + os.tmpdir());
  } catch (e) {
    append("[tap] tmpdir NOT writable " + os.tmpdir() + " (" + (e && e.code) + ")");
  }

  installTee("stdout");
  installTee("stderr");

  // 监听诊断：node 的 listen EACCES/EADDRINUSE 栈里只有地址没有端口，这里把请求的 host:port
  // 与最终绑定的地址都记下来；同时识别 <1024 的特权端口（Android 应用绑不了，必然 EACCES）。
  // 注意只加 "listening" 监听，不接管 "error"，不改变原进程的失败语义。
  try {
    var net = require("net");
    var originalListen = net.Server.prototype.listen;
    net.Server.prototype.listen = function () {
      var args = Array.prototype.slice.call(arguments);
      var host = "?";
      var port = "?";
      if (typeof args[0] === "number") {
        port = args[0];
        host = typeof args[1] === "string" ? args[1] : "default";
      } else if (args[0] && typeof args[0] === "object") {
        port = typeof args[0].port === "number" ? args[0].port : "?";
        host = args[0].host || "default";
      } else {
        append("[tap] listen unix=" + String(args[0]));
      }
      var forced = Number(process.env.ZMO_FORCE_PORT);
      if (forced > 0 && (port === 0 || port === "?")) {
        append("[tap] force port " + forced + " (requested " + port + ")");
        if (typeof args[0] === "number") { args[0] = forced; } else if (args[0] && typeof args[0] === "object") { args[0].port = forced; }
        port = forced;
      }
      if (typeof port === "number" && port > 0 && port < 1024) {
        append("[tap] WARN privileged port host=" + host + " port=" + port + " (Android 应用无法绑定 <1024，将 EACCES)");
      } else {
        append("[tap] listen host=" + host + " port=" + port);
      }
      var self = this;
      self.once("listening", function () {
        try { append("[tap] listening " + JSON.stringify(self.address())); } catch (e) { /* 忽略 */ }
      });
      return originalListen.apply(self, args);
    };
  } catch (e) {
    append("[tap] net patch failed " + String(e));
  }
  process.on("uncaughtException", function (error) {
    append("[tap] uncaughtException " + (error && error.stack ? error.stack : String(error)));
    process.exitCode = 1;
  });
  process.on("unhandledRejection", function (error) {
    append("[tap] unhandledRejection " + (error && error.stack ? error.stack : String(error)));
  });
  process.on("warning", function (warning) {
    append("[tap] warning " + (warning && warning.stack ? warning.stack : String(warning)));
  });
  process.on("exit", function (code) {
    append("[tap] exit role=" + role + " pid=" + process.pid + " code=" + code);
  });
} catch (error) {
  try { require("fs").appendFileSync("./zmo-core-tap-error.log", String(error && error.stack ? error.stack : error) + "\n"); } catch (e) { /* 无路可写 */ }
}
""".trimIndent()
}
