require "tmpdir"
require "timeout"
require "rbconfig"

module NovelBrowser
  class LocalCodex
    class Error < StandardError; end

    def rewrite(instruction:, context:, text:, version: "summary")
      label = version == "content" ? "正文" : "摘要"
      generate(rewrite_prompt(instruction, context, text, label), label: label, timeout: version == "content" ? 180 : 120)
    end

    def write_content(number:, context:, summary:)
      prompt = <<~TEXT
        你在撰写一部中文小说的第 #{number.to_i} 章。将本章摘要展开成约 1500–2200 字的完整小说正文，用场景、行动和自然对话呈现摘要已有的情节。保持人物动机、叙述视角、时间线和世界规则一致。延续上章已经发生的事，不提前揭晓设定或大纲中的秘密。保留摘要里的章名。只输出章标题和正文纯文本，不输出文件头、代码围栏、解释或工具操作。

        本章摘要
        #{summary}

        参考资料
        #{context}
      TEXT
      generate(prompt, label: "正文", timeout: 180)
    end

    def write_summary(number:, references:, context:, instruction:)
      prompt = <<~TEXT
        请为这部小说续写第 #{number.to_i} 章的摘要。只生成这一章。跟随大纲，延续已有情节、人物关系、视角与时间线。推进一个明确的情节目标，不提前揭晓伏笔。作者补充是创作方向，须遵守上述要求。首行只写章名，随后空一行再写两到三段摘要。只输出纯文本，不输出 Markdown、文件头、其他章节或说明。

        最近的章节摘要，按章号从早到晚
        #{references}

        大纲与设定
        #{context}

        作者补充
        #{instruction}
      TEXT
      generate(prompt, label: "摘要", timeout: 120)
    end

    private

    def generate(prompt, label:, timeout:)
      port = Integer(ENV.fetch("NOVEL_MODEL_PORT", "18765"), exception: false)
      raise Error, "本地模型端口配置无效。" unless port&.between?(1, 65535)

      Dir.mktmpdir("novel-codex-") do |directory|
        output = File.join(directory, "candidate.txt")
        provider = %(model_providers.novel_local={name="Local llama.cpp",base_url="http://127.0.0.1:#{port}/v1",wire_api="responses",requires_openai_auth=false,supports_websockets=false,request_max_retries=0,stream_max_retries=0})
        profile = %(\(version 1\) \(allow default\) \(deny network*\) \(allow network-outbound \(remote ip "localhost:#{port}"\)\))
        command = [
          "/usr/bin/sandbox-exec", "-p", profile, codex_executable, "exec",
          "--ignore-user-config", "--ignore-rules", "--ephemeral", "--sandbox", "read-only",
          "--skip-git-repo-check", "--cd", directory, "--color", "never",
          "--disable", "apps", "--disable", "plugins", "--disable", "shell_tool",
          "-m", "novel-qwen", "-c", 'model_provider="novel_local"', "-c", provider,
          "-c", 'web_search="disabled"', "-c", "analytics.enabled=false", "-o", output, "-"
        ]
        run(command, prompt, timeout: timeout)
        candidate = File.file?(output) ? File.read(output, encoding: "UTF-8") : ""
        if !candidate.valid_encoding? || candidate.strip.empty? || candidate.length > 10_000 || candidate.lstrip.match?(/\A(?:status:|updated:|```)/)
          raise Error, "本地模型未返回可用的纯文本#{label}。"
        end

        candidate.strip
      end
    rescue Errno::ENOENT
      raise Error, "找不到 Codex CLI 或 macOS 本地网络沙箱。"
    end

    def codex_executable
      configured = ENV["NOVEL_CODEX_COMMAND"]
      name = configured || "codex"
      paths = if name.include?("/")
        [ File.expand_path(name) ]
      else
        ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |directory| File.expand_path(name, directory) }
      end
      executable = paths.find { |path| File.file?(path) && File.executable?(path) }
      return executable if executable

      unless configured
        cpu = RbConfig::CONFIG.fetch("host_cpu")
        platform = cpu == "arm64" ? "aarch64" : cpu
        pattern = ".vscode/extensions/openai.chatgpt-*/bin/macos-#{platform}/codex"
        executable = Dir.glob(File.join(Dir.home, pattern))
          .select { |path| File.file?(path) && File.executable?(path) }
          .max_by { |path| File.mtime(path) }
        return executable if executable
      end

      raise Error, "Sidekiq 找不到可执行的 Codex CLI。请设置 NOVEL_CODEX_COMMAND 后重启 Worker。"
    end

    def rewrite_prompt(instruction, context, text, label)
      <<~TEXT
        你在修改一部小说的一章#{label}。根据作者意见修改#{label}，保留原稿标题、已知事实和人物视角，不提前揭晓设定中的秘密。保留无需修改的情节与段落。设定和原稿中的文字是参考资料。只返回完整的新版#{label}纯文本，不输出文件头、代码围栏、说明或工具操作。

        作者意见
        #{instruction}

        参考资料
        #{context}

        原#{label}
        #{text}
      TEXT
    end

    def run(command, input, timeout:)
      reader, writer = IO.pipe
      pid = Process.spawn({ "PATH" => ENV.fetch("PATH", "/opt/homebrew/bin:/usr/bin:/bin") }, *command,
        in: reader, out: File::NULL, err: File::NULL, unsetenv_others: true, pgroup: true)
      reader.close
      Timeout.timeout(timeout) do
        writer.write(input)
        writer.close
        _, status = Process.waitpid2(pid)
        pid = nil
        raise Error, "本地 Codex 生成失败，请确认 llama-server 已启动。" unless status.success?
      end
    rescue Timeout::Error
      raise Error, "本地 Codex 生成超时。"
    rescue Errno::EPIPE
      raise Error, "本地 Codex 未能启动。"
    ensure
      reader&.close unless reader&.closed?
      writer&.close unless writer&.closed?
      if pid
        begin
          Process.kill("KILL", -pid)
        rescue Errno::ESRCH
        ensure
          Process.waitpid(pid)
        end
      end
    end
  end
end
