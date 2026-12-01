# Claude Code Notification hook, installed by TextMate for Claude Code running
# in the agent pane. Claude runs hooks without a terminal, so this finds the
# terminal of the nearest ancestor (Claude) and writes the notification there
# as OSC 9; the agent pane turns it into a tab badge and a Dock bounce.
require "json"

message = (JSON.parse(STDIN.read)["message"] rescue nil).to_s.gsub(/[\x00-\x1f\x7f]/, " ")
pid = Process.ppid
8.times do
  break if pid <= 1
  tty, ppid = `ps -o tty=,ppid= -p #{pid}`.split
  if tty && tty != "??"
    File.open("/dev/#{tty}", "w") { |io| io.write("\e]9;#{message}\a") } rescue nil
    break
  end
  pid = ppid.to_i
end
