require "test_helper"
require "open3"

class WorkerCheckTest < ActiveSupport::TestCase
  test "deployment checks for a retired worker without modifying containers" do
    Dir.mktmpdir do |dir|
      # Run the hook's remote command locally, with an isolated Docker stand-in.
      bin = File.join(dir, "bin")
      Dir.mkdir(bin)
      File.write("#{bin}/kamal", <<~SH)
        #!/bin/sh
        [ "$1 $2" = "server exec" ] || exit 2
        shift 2
        exec /bin/sh -c "$*"
      SH
      File.write("#{bin}/docker", <<~SH)
        #!/bin/sh
        [ "$*" = "ps --filter label=service=richard_bday --filter label=role=job --format {{.Names}}" ] || exit 2
        echo "$WORKERS"
        exit "$DOCKER_STATUS"
      SH
      File.chmod(0o755, "#{bin}/kamal", "#{bin}/docker")

      check = lambda do |workers, status = 0|
        env = { "PATH" => bin, "WORKERS" => workers, "DOCKER_STATUS" => status.to_s }
        Open3.capture2e(env, Rails.root.join(".kamal/hooks/post-deploy").to_s, chdir: dir)
      end

      output, status = check.call("")
      assert status.success?, output
      output, status = check.call("richard_bday-job-5580b2d")
      refute status.success?
      assert_includes output, "richard_bday-job-5580b2d"
      refute check.call("", 1).last.success?
    end
  end
end
