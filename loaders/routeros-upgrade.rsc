# Loader: downloads routeros-upgrade.rsc from the stable branch of github.com/Adipsys/mikrotik-scripts and runs it.
# Paste this text once (Cloutik task, terminal or /import). New versions are picked up from the stable branch.
# Needs HTTPS access to raw.githubusercontent.com. Messages go to the router log with the prefix "loader:".
# RouterOS 6 has no trusted CA store: the certificate is checked on RouterOS 7 only.
:local name "routeros-upgrade.rsc"
:local url ("https://raw.githubusercontent.com/Adipsys/mikrotik-scripts/stable/" . $name)
:local dst ("loader-" . $name)
:local cc "yes"
:if ([:pick [/system resource get version] 0 1] = "6") do={ :set cc "no" }
:do { /file remove [find where name=$dst] } on-error={}
:do {
  /tool fetch url=$url dst-path=$dst check-certificate=$cc
  :log info ("loader: " . $name . " downloaded, running it")
  /import file-name=$dst
} on-error={
  :log error ("loader: " . $name . " could not be downloaded or failed, see the messages above")
}
:do { /file remove [find where name=$dst] } on-error={}
