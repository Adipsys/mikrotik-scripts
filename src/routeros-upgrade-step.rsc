# MikroTik upgrade: v6 -> latest 6.49 -> latest v7 stable -> RouterBOOT
# One step per run. Reboots only after verification. Run again until "DONE".
# All messages go to the router log with the prefix "upgrade:"
# RouterOS 6.48 and 7.x
# Automatic chaining: if the scheduler "upgrade-auto" (start-time=startup) runs this script, every step
# follows on its own after the reboot; the scheduler is removed on "DONE" or "STOP" (see routeros-upgrade.rsc)

:local info do={ :put $1; :log info ("upgrade: " . $1) }
:local warn do={ :put $1; :log warning ("upgrade: " . $1) }

:global upgradeRunning
:if ($upgradeRunning = true) do={ $warn "STOP: already running on this router"; :error "locked" }
:set upgradeRunning true
:local reboot false

# just after a boot (automatic chaining): give the WAN and DNS time to come up
:if ([/system resource get uptime] < 00:03:00) do={ $info "router just started, waiting 60 s"; :delay 60s }

:do {
  :local cur [/system package update get installed-version]
  :local d1 [:find $cur "."]
  :if ([:typeof $d1] = "nil") do={ $warn ("STOP: unreadable version " . $cur); :error "version" }
  :local d2 [:find $cur "." ($d1 + 1)]
  :if ([:typeof $d2] = "nil") do={ :set d2 [:len $cur] }
  :local major [:tonum [:pick $cur 0 $d1]]
  :local minor [:tonum [:pick $cur ($d1 + 1) $d2]]
  $info ("installed RouterOS " . $cur)

  /system package update set channel=stable
  :local st ""
  :local i 0
  # up to 5 attempts, 30 s apart: the network can be slow to come back after a reboot
  :local try 0
  :while ($try < 5) do={
    :do { /system package update check-for-updates } on-error={}
    :set i 0
    :while ($i < 60) do={
      :set st [/system package update get status]
      :if (([:typeof [:find $st "available"]] != "nil") || ([:typeof [:find $st "up to date"]] != "nil") || ([:typeof [:find $st "ERROR"]] != "nil")) do={ :set i 60 } else={ :delay 1s; :set i ($i + 1) }
    }
    :if (([:typeof [:find $st "available"]] != "nil") || ([:typeof [:find $st "up to date"]] != "nil")) do={ :set try 5 } else={
      :set try ($try + 1)
      :if ($try < 5) do={ $info ("update check failed (" . $st . "), new attempt in 30 s"); :delay 30s }
    }
  }
  $info ("stable channel: " . $st)
  :if (([:typeof [:find $st "available"]] = "nil") && ([:typeof [:find $st "up to date"]] = "nil")) do={ $warn ("STOP: update check failed (" . $st . ")"); :error "check" }
  :local avail ([:typeof [:find $st "New version is available"]] != "nil")

  :if (($major = 6) && ($avail = false)) do={
    :if ($minor != 49) do={ $warn "STOP: v6 up to date but not 6.49, manual check required"; :error "v6" }
    # channel name in a variable: "upgrade" only exists in v6, a literal would be rejected by the v7 parser
    :local v7channel "upgrade"
    /system package update set channel=$v7channel
    /system package update check-for-updates
    :set i 0
    :while ($i < 60) do={
      :set st [/system package update get status]
      :if (([:typeof [:find $st "available"]] != "nil") || ([:typeof [:find $st "up to date"]] != "nil") || ([:typeof [:find $st "ERROR"]] != "nil")) do={ :set i 60 } else={ :delay 1s; :set i ($i + 1) }
    }
    $info ("upgrade channel (v7): " . $st)
    :if ([:typeof [:find $st "New version is available"]] = "nil") do={ $warn "STOP: no v7 version offered"; :error "v7" }
    :set avail true
  }
  :if (($major != 6) && ($major != 7)) do={ $warn "STOP: unsupported major version"; :error "major" }

  # SMIPS (hAP lite, hAP mini, cAP lite...): from 7.20 the hotspot is a separate package (hotspot-X-smips.npk)
  :local smips ([/system resource get architecture-name] = "smips")
  # $1 = version, returns true if >= 7.20
  :local needHs do={
    :local p1 [:find $1 "."]
    :local p2 [:find $1 "." ($p1 + 1)]
    :if ([:typeof $p2] = "nil") do={ :set p2 [:len $1] }
    :local ma [:tonum [:pick $1 0 $p1]]
    :local mi [:tonum [:pick $1 ($p1 + 1) $p2]]
    :return (($ma > 7) || (($ma = 7) && ($mi >= 20)))
  }
  # $1 = version, fetches the hotspot package next to the RouterOS one, returns true if the file is there
  :local getHs do={
    :local f ("hotspot-" . $1 . "-smips.npk")
    :do { /tool fetch url=("https://download.mikrotik.com/routeros/" . $1 . "/" . $f) dst-path=$f } on-error={}
    :delay 2s
    :local id [/file find name=$f]
    :if ([:len $id] = 0) do={ :return false }
    :return ([/file get $id size] > 0)
  }

  :if ($avail = true) do={
    :local new [/system package update get latest-version]
    :local free [/system resource get free-hdd-space]
    # devices with a "flash" folder (hEX, hAP...): the root is in RAM and wiped at reboot, the package is downloaded
    # to RAM (seen on hEX 6.48.6: flash space unchanged, ~9 MB RAM used) -> check RAM, keep the backup in flash/
    :local hasFlash ([:len [/file find where name="flash"]] > 0)
    :local bk ("before-upgrade-" . $cur)
    :if ($hasFlash = true) do={
      :set bk ("flash/" . $bk)
      :local ram [/system resource get free-memory]
      :if ($ram < 33554432) do={ $warn ("STOP: not enough free RAM (" . ($ram / 1048576) . " MB)"); :error "space" }
      :if ($free < 1048576) do={ $warn ("STOP: not enough free flash for the backup (" . ($free / 1024) . " KB)"); :error "space" }
    } else={
      # 16 MB on normal devices; SMIPS only has 16 MB of flash in total, the download check below is the real guard
      :local minFree 16777216
      :if ($smips = true) do={ :set minFree 8388608 }
      :if ($free < $minFree) do={ $warn ("STOP: not enough free space (" . ($free / 1048576) . " MB)"); :error "space" }
    }
    /system backup save name=$bk
    /export file=$bk
    $info ("backup saved: " . $bk . ".backup / .rsc")
    $info ("downloading " . $cur . " -> " . $new)
    /system package update download
    :set st [/system package update get status]
    :if ([:typeof [:find $st "Downloaded"]] = "nil") do={ $warn ("STOP: download not confirmed (" . $st . "), no reboot"); :error "download" }
    :if (($smips = true) && ([$needHs $new] = true)) do={
      :if ([$getHs $new] = false) do={
        # never reboot without the hotspot package: remove the downloaded packages so a later reboot installs nothing
        /file remove [find where name~"\\.npk\$"]
        $warn ("STOP: hotspot package " . $new . " not downloaded, RouterOS package removed, no reboot")
        :error "hotspot"
      }
      $info ("hotspot package " . $new . " downloaded")
    }
    $warn ("OK: RouterOS " . $cur . " -> " . $new . " downloaded, rebooting in 15 s, run again afterwards")
    :set reboot true
  } else={
    # SMIPS already on 7.20+ without the hotspot package (upgraded by hand or by an older version of this script)
    # the menu is tested at run time (:parse): since 7.18 /system package also lists packages that are only available
    :if (($smips = true) && ([$needHs $cur] = true)) do={
      :local hsOk true
      :do { :local c [:parse "/ip hotspot print count-only"]; $c } on-error={ :set hsOk false }
      :if ($hsOk = false) do={
        :if ([$getHs $cur] = false) do={ $warn ("STOP: hotspot package missing and download of " . $cur . " failed"); :error "hotspot" }
        $warn ("OK: hotspot package " . $cur . " downloaded, rebooting in 15 s, run again afterwards")
        :set reboot true
      }
    }
    :local isRb false
    :if ($reboot = false) do={ :do { :set isRb [/system routerboard get routerboard] } on-error={ :set isRb false } }
    :if ($isRb = true) do={
      :local fwCur [/system routerboard get current-firmware]
      :local fwNew [/system routerboard get upgrade-firmware]
      :if ($fwCur != $fwNew) do={
        /system routerboard upgrade
        $warn ("OK: RouterBOOT " . $fwCur . " -> " . $fwNew . ", rebooting in 15 s, run again afterwards")
        :set reboot true
      } else={
        $warn ("DONE: RouterOS " . $cur . ", RouterBOOT " . $fwCur)
      }
    } else={
      :if ($reboot = false) do={ $warn ("DONE: RouterOS " . $cur . " (no RouterBOOT on this device)") }
    }
  }
} on-error={
  :log error "upgrade: stopped without reboot (see STOP message)"
}

:if ($reboot = true) do={
  :execute ":delay 15s; /system reboot"
} else={
  # DONE or STOP: end of the automatic chaining
  :if ([:len [/system scheduler find where name="upgrade-auto"]] > 0) do={
    /system scheduler remove [find where name="upgrade-auto"]
    $info "automatic chaining finished, scheduler upgrade-auto removed"
  }
  :set upgradeRunning false
}
