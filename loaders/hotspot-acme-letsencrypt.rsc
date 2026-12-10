# Loader: downloads hotspot-acme-letsencrypt.rsc from the stable branch of github.com/Adipsys/mikrotik-scripts and runs it.
# Paste this text once (Cloutik task, terminal or /import). New versions are picked up from the stable branch.
# Needs HTTPS access to raw.githubusercontent.com. Messages go to the router log with the prefix "loader:".
:local name "hotspot-acme-letsencrypt.rsc"
:local url ("https://raw.githubusercontent.com/Adipsys/mikrotik-scripts/stable/" . $name)
:local dst ("loader-" . $name)
:do { /file remove [find where name=$dst] } on-error={}
:do {
  /tool fetch url=$url dst-path=$dst check-certificate=yes
  :log info ("loader: " . $name . " downloaded, running it")
  /import file-name=$dst
} on-error={
  :log error ("loader: " . $name . " could not be downloaded or failed, see the messages above")
}
:do { /file remove [find where name=$dst] } on-error={}
