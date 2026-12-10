# MikroTik IP Cloud DDNS + ACME Let's Encrypt + external captive portal
# RouterOS 7.23 minimum
# Only active HotSpot servers whose login.html calls HM (hotspot.php) are configured, the others are left untouched
# No firewall, RADIUS, DNS or management service configuration is modified
# DHCP: only option 114 (captive portal API) is updated or created
# Hotspot files: api.json only (created if missing, rebuilt if not JSON with a backup, user-portal-url quoted if needed)
# All messages go to the router log with the prefix "acme:"

:log info "acme: HotSpot ACME automatic configuration started"

# ------------------------------------------------------------
# RouterOS 7.23 minimum
# ------------------------------------------------------------

:local rosVersion [/system resource get version]
:local firstDot [:find $rosVersion "."]

:if ([:typeof $firstDot] = "nil") do={
    :log error ("acme: ACME aborted: unable to parse RouterOS version " . $rosVersion)
    :error "Unable to parse RouterOS version"
}

:local minorStart ($firstDot + 1)
:local minorEnd [:find $rosVersion "." $minorStart]

:if ([:typeof $minorEnd] = "nil") do={
    :set minorEnd [:find $rosVersion " " $minorStart]
}

:if ([:typeof $minorEnd] = "nil") do={
    :set minorEnd [:len $rosVersion]
}

:local rosMajor [:tonum [:pick $rosVersion 0 $firstDot]]
:local rosMinor [:tonum [:pick $rosVersion $minorStart $minorEnd]]

:if (([:typeof $rosMajor] = "nil") || ([:typeof $rosMinor] = "nil")) do={
    :log error ("acme: ACME aborted: unable to parse RouterOS version " . $rosVersion)
    :error "Unable to parse RouterOS version"
}

:if (($rosMajor < 7) || (($rosMajor = 7) && ($rosMinor < 23))) do={
    :log error ("acme: ACME aborted: RouterOS 7.23 minimum required (" . $rosVersion . ")")
    :error "RouterOS 7.23 minimum required"
}

:log info ("acme: RouterOS version check passed: " . $rosVersion)

# ------------------------------------------------------------
# HM HotSpot servers = active servers whose login.html calls the HM portal (hotspot.php?login_url=)
# Other HotSpot servers (local portal...) and disabled ones are left untouched
# ------------------------------------------------------------

:local hmMarker "hotspot.php?login_url="
:local hmServers [:toarray ""]
:local hmProfiles [:toarray ""]

:foreach hsId in=[/ip hotspot find where disabled=no] do={
    :local hsName [/ip hotspot get $hsId name]
    :local hsProfile [/ip hotspot get $hsId profile]
    :local hsProfileIds [/ip hotspot profile find where name=$hsProfile]
    :if ([:len $hsProfileIds] = 1) do={
        :local hsProfileId [:pick $hsProfileIds 0]
        :local loginFile ([/ip hotspot profile get $hsProfileId html-directory] . "/login.html")
        :local loginIds [/file find where name=$loginFile]
        :local isHm false
        :if ([:len $loginIds] = 1) do={
            :if ([:typeof [:find [/file get [:pick $loginIds 0] contents] $hmMarker]] != "nil") do={
                :set isHm true
            }
        }
        :if ($isHm = true) do={
            :set hmServers ($hmServers, $hsId)
            :if ([:typeof [:find $hmProfiles $hsProfileId]] = "nil") do={
                :set hmProfiles ($hmProfiles, $hsProfileId)
            }
            :log info ("acme: HM hotspot server: " . $hsName . " (profile " . $hsProfile . ")")
        } else={
            :log info ("acme: hotspot server " . $hsName . ": " . $loginFile . " does not call HM, skipped")
        }
    } else={
        :log warning ("acme: hotspot server " . $hsName . ": profile " . $hsProfile . " not found, skipped")
    }
}

:if ([:len $hmServers] = 0) do={
    :log error "acme: ACME aborted: no active HM hotspot server (login.html calling hotspot.php)"
    :error "No active HM hotspot server"
}

# ------------------------------------------------------------
# MikroTik IP Cloud DDNS
# ------------------------------------------------------------

/ip cloud set ddns-enabled=yes
/ip cloud force-update

:local fqdn ""
:local cloudRetry 0

:while (([:len $fqdn] = 0) && ($cloudRetry < 30)) do={
    :delay 1s
    :set fqdn [/ip cloud get dns-name]
    :set cloudRetry ($cloudRetry + 1)
}

:if ([:len $fqdn] = 0) do={
    :local cloudStatus [/ip cloud get status]
    :log error ("acme: ACME aborted: MikroTik IP Cloud unavailable, status=" . $cloudStatus)
    :error "MikroTik IP Cloud unavailable"
}

:local cloudSuffix ".sn.mynetname.net"
:local fqdnLength [:len $fqdn]
:local suffixLength [:len $cloudSuffix]

:if (($fqdnLength <= $suffixLength) || ([:pick $fqdn ($fqdnLength - $suffixLength) $fqdnLength] != $cloudSuffix)) do={
    :log error ("acme: ACME aborted: invalid MikroTik IP Cloud DNS name " . $fqdn)
    :error "Invalid MikroTik DDNS domain"
}

:log info ("acme: MikroTik IP Cloud DNS name: " . $fqdn)

# ------------------------------------------------------------
# ACME certificate
# Existing non-ACME certificates are never replaced
# ------------------------------------------------------------

:local certName $fqdn
:local certificateIds [/certificate find where name=$certName]
:local certificateId ""

:if ([:len $certificateIds] > 1) do={
    :log error ("acme: ACME aborted: multiple certificates use the name " . $certName)
    :error "Certificate name is ambiguous"
}

:if ([:len $certificateIds] = 1) do={
    :set certificateId [:pick $certificateIds 0]

    :local existingDomains ""

    :do {
        :set existingDomains [:tostr [/certificate get $certificateId domain-names]]
    } on-error={}

    :if ([:len [/certificate find acme-managed name=$certName]] = 0) do={
        :log error ("acme: ACME aborted: certificate is not ACME-managed: " . $certName)
        :error "Existing certificate is not ACME-managed"
    }

    :if ($existingDomains != $fqdn) do={
        :log error ("acme: ACME aborted: existing ACME certificate domain mismatch: " . $existingDomains)
        :error "Existing ACME certificate domain mismatch"
    }

    :log info ("acme: Existing ACME certificate found: " . $certName)
} else={
    :log info ("acme: Creating ACME certificate for " . $fqdn)

    :do {
        /certificate add-acme name=$certName domain-names=$fqdn
    } on-error={
        :log error ("acme: ACME aborted: certificate request failed for " . $fqdn)
        :error "ACME certificate request failed"
    }
}

# ------------------------------------------------------------
# Wait for certificate issuance
# ------------------------------------------------------------

:local certificateReady false
:local certificateRetry 0

:while (($certificateReady = false) && ($certificateRetry < 180)) do={
    :set certificateIds [/certificate find where name=$certName]

    :if ([:len $certificateIds] = 1) do={
        :set certificateId [:pick $certificateIds 0]

        :local expiresAfter 0s

        :do {
            :set expiresAfter [/certificate get $certificateId expires-after]
        } on-error={}

        :if ($expiresAfter > 0s) do={
            :set certificateReady true
        }
    }

    :if ($certificateReady = false) do={
        :delay 1s
    }

    :set certificateRetry ($certificateRetry + 1)
}

:if ($certificateReady = false) do={
    :local acmeStatus ""

    :if ([:len $certificateIds] = 1) do={
        :do {
            :set acmeStatus [/certificate get $certificateId acme-status]
        } on-error={}
    }

    :log error ("acme: ACME failed: certificate was not issued for " . $fqdn . " status=" . $acmeStatus)
    :error "ACME certificate was not issued"
}

:log info ("acme: Valid ACME certificate available: " . $certName)

# ------------------------------------------------------------
# Each HM HotSpot profile: HTTPS name, certificate, login methods
# Existing login methods are preserved, http-pap and https are added when missing
# A profile that cannot be configured is rolled back and the script stops
# ------------------------------------------------------------

:foreach profileId in=$hmProfiles do={
    :local profileName [/ip hotspot profile get $profileId name]
    :local oldDnsName [/ip hotspot profile get $profileId dns-name]
    :local oldSslCertificate [/ip hotspot profile get $profileId ssl-certificate]
    :local oldLoginBy [:toarray [/ip hotspot profile get $profileId login-by]]
    :local newLoginBy $oldLoginBy
    :local hasHttpPap false
    :local hasHttps false

    :foreach loginMethod in=$oldLoginBy do={
        :if ($loginMethod = "http-pap") do={ :set hasHttpPap true }
        :if ($loginMethod = "https") do={ :set hasHttps true }
    }
    :if ($hasHttpPap = false) do={ :set newLoginBy ($newLoginBy, "http-pap") }
    :if ($hasHttps = false) do={ :set newLoginBy ($newLoginBy, "https") }

    :log info ("acme: profile " . $profileName . ": existing login methods preserved: " . [:tostr $oldLoginBy])

    :local profileValid true
    :do {
        /ip hotspot profile set $profileId dns-name=$fqdn ssl-certificate=$certName login-by=$newLoginBy
    } on-error={
        :set profileValid false
    }

    :if ($profileValid = true) do={
        :local verifiedHttpPap false
        :local verifiedHttps false
        :foreach loginMethod in=[:toarray [/ip hotspot profile get $profileId login-by]] do={
            :if ($loginMethod = "http-pap") do={ :set verifiedHttpPap true }
            :if ($loginMethod = "https") do={ :set verifiedHttps true }
        }
        :if ([/ip hotspot profile get $profileId dns-name] != $fqdn) do={ :set profileValid false }
        :if ([/ip hotspot profile get $profileId ssl-certificate] != $certName) do={ :set profileValid false }
        :if (($verifiedHttpPap = false) || ($verifiedHttps = false)) do={ :set profileValid false }
    }

    :if ($profileValid = false) do={
        :do {
            /ip hotspot profile set $profileId dns-name=$oldDnsName ssl-certificate=$oldSslCertificate login-by=$oldLoginBy
        } on-error={
            :log error ("acme: Rollback failed: manually verify the HotSpot profile " . $profileName)
        }
        :log error ("acme: ACME aborted: unable to configure hotspot profile " . $profileName)
        :error "HotSpot profile configuration failed"
    }

    :log info ("acme: HotSpot profile configured: " . $profileName)
}

# ------------------------------------------------------------
# DHCP option 114 (captive portal API, RFC 8910): point it to the new HTTPS name
# 1. Existing options with code 114 are updated; if none exists, "iOS-CNA" is created
# 2. For each address of each HM hotspot interface, the DHCP network that serves it (the most specific
#    one containing the address, as the DHCP server picks it) must send it: if it does not already send
#    a code 114 option (directly or through its DHCP server option set), one is added
# ------------------------------------------------------------

:local nonFatalErrors 0
:local capportValue ("'https://" . $fqdn . "/api'")
:local capportIds [/ip dhcp-server option find where code=114]
:local capportNames [:toarray ""]

:if ([:len $capportIds] = 0) do={
    :do {
        /ip dhcp-server option add name="iOS-CNA" code=114 value=$capportValue
        :set capportNames ($capportNames, "iOS-CNA")
        :log info ("acme: DHCP option 114 iOS-CNA created: " . $capportValue)
    } on-error={
        :log error "acme: DHCP option 114 iOS-CNA: creation failed (name already used by another code?), add it by hand"
        :set nonFatalErrors ($nonFatalErrors + 1)
    }
} else={
    :foreach capportId in=$capportIds do={
        :local capportName [/ip dhcp-server option get $capportId name]
        :local capportOld [/ip dhcp-server option get $capportId value]
        :set capportNames ($capportNames, $capportName)
        :if ($capportOld != $capportValue) do={
            :do {
                /ip dhcp-server option set $capportId value=$capportValue
                :log info ("acme: DHCP option 114 " . $capportName . ": " . $capportOld . " -> " . $capportValue)
            } on-error={
                :log error ("acme: DHCP option 114 " . $capportName . ": update failed, still " . $capportOld)
                :set nonFatalErrors ($nonFatalErrors + 1)
            }
        } else={
            :log info ("acme: DHCP option 114 " . $capportName . " already set: " . $capportValue)
        }
    }
}

:if ([:len $capportNames] > 0) do={
    # option added to a network that has none (the first one found)
    :local capportName [:pick $capportNames 0]
    :foreach hsId in=$hmServers do={
        :local hsName [/ip hotspot get $hsId name]
        :local hsInterface [/ip hotspot get $hsId interface]

        # code 114 options already sent by the DHCP server(s) of the interface through an option set
        :local bySet false
        :foreach srvId in=[/ip dhcp-server find where interface=$hsInterface] do={
            :local setName [:tostr [/ip dhcp-server get $srvId dhcp-option-set]]
            :if (([:len $setName] > 0) && ($setName != "none")) do={
                :foreach setId in=[/ip dhcp-server option sets find where name=$setName] do={
                    :local setOptions [:toarray [/ip dhcp-server option sets get $setId options]]
                    :foreach n in=$capportNames do={
                        :if ([:typeof [:find $setOptions $n]] != "nil") do={ :set bySet true }
                    }
                }
            }
        }

        :local networks 0
        :foreach addressId in=[/ip address find where interface=$hsInterface and disabled=no] do={
            :local address [/ip address get $addressId address]
            :local ifIp [:toip [:pick $address 0 [:find $address "/"]]]
            # DHCP network used for this address = the most specific one that contains it (as the DHCP server does)
            :local bestId ""
            :local bestLen -1
            :foreach candId in=[/ip dhcp-server network find] do={
                :local candNet [/ip dhcp-server network get $candId address]
                :if ($ifIp in $candNet) do={
                    :local candStr [:tostr $candNet]
                    :local candLen [:tonum [:pick $candStr ([:find $candStr "/"] + 1) [:len $candStr]]]
                    :if ($candLen > $bestLen) do={
                        :set bestId $candId
                        :set bestLen $candLen
                    }
                }
            }
            :local bestIds [:toarray ""]
            :if ($bestLen >= 0) do={ :set bestIds ($bestIds, $bestId) }
            :foreach netId in=$bestIds do={
                :local netKey [:tostr [/ip dhcp-server network get $netId address]]
                :set networks ($networks + 1)
                :local netOptions [:toarray [/ip dhcp-server network get $netId dhcp-option]]
                :local sent ""
                :foreach n in=$capportNames do={
                    :if ([:typeof [:find $netOptions $n]] != "nil") do={ :set sent $n }
                }
                :if ([:len $sent] > 0) do={
                    :log info ("acme: hotspot " . $hsName . ": DHCP network " . $netKey . " already sends option 114 " . $sent)
                } else={
                    :if ($bySet = true) do={
                        :log info ("acme: hotspot " . $hsName . ": DHCP network " . $netKey . " sends option 114 through its DHCP server option set")
                    } else={
                        :do {
                            /ip dhcp-server network set $netId dhcp-option=($netOptions, $capportName)
                            :log info ("acme: hotspot " . $hsName . ": DHCP option 114 " . $capportName . " added to DHCP network " . $netKey)
                        } on-error={
                            :log error ("acme: hotspot " . $hsName . ": DHCP option 114 " . $capportName . " could not be added to DHCP network " . $netKey)
                            :set nonFatalErrors ($nonFatalErrors + 1)
                        }
                    }
                }
            }
        }
        :if ($networks = 0) do={
            :log warning ("acme: hotspot " . $hsName . ": no DHCP network found for interface " . $hsInterface . ", add option 114 " . $capportName . " by hand")
        }
    }
}

# ------------------------------------------------------------
# api.json (captive portal API served at /api, announced by DHCP option 114)
# - missing (hotspot set up before RouterOS 7.3): created from the HM template, with the portal URL
#   taken from the profile's login.html
# - not a captive portal file (no "captive" key, e.g. a copy of login.html): saved as api.json.bak,
#   then rebuilt the same way
# - valid: only the user-portal-url value is put between quotes when needed (HM template bug),
#   then spaces are removed from it (hand edit "https: //host") and a non-https URL is reported
# ------------------------------------------------------------

:foreach profileId in=$hmProfiles do={
    :local htmlDir [/ip hotspot profile get $profileId html-directory]
    :local apiFile ($htmlDir . "/api.json")
    :local apiIds [/file find where name=$apiFile]
    :local apiText ""
    :local rebuild false
    :local checkQuotes false

    :if ([:len $apiIds] = 0) do={
        :set rebuild true
        :log info ("acme: api.json: " . $apiFile . " missing, creating it")
    } else={
        :set apiText [/file get [:pick $apiIds 0] contents]
        :if ([:typeof [:find $apiText "\"captive\""]] = "nil") do={
            :local bakFile ($apiFile . ".bak")
            :do {
                :if ([:len [/file find where name=$bakFile]] = 0) do={
                    /file add name=$bakFile contents=$apiText
                } else={
                    /file set [/file find where name=$bakFile] contents=$apiText
                }
            } on-error={}
            :local bakIds [/file find where name=$bakFile]
            :if (([:len $bakIds] = 1) && ([/file get [:pick $bakIds 0] contents] = $apiText)) do={
                :set rebuild true
                :log warning ("acme: api.json: " . $apiFile . " is not a captive portal file, saved as " . $bakFile . ", rebuilding it")
            } else={
                :log error ("acme: api.json: " . $apiFile . " is not a captive portal file and could not be saved, left as is: fix it by hand")
                :set nonFatalErrors ($nonFatalErrors + 1)
            }
        } else={
            :set checkQuotes true
        }
    }

    :if ($rebuild = true) do={
        # portal URL = the http(s) URL of login.html that contains the HM marker
        :local portalUrl ""
        :local loginIds [/file find where name=($htmlDir . "/login.html")]
        :if ([:len $loginIds] = 1) do={
            :local loginText [/file get [:pick $loginIds 0] contents]
            :local mPos [:find $loginText $hmMarker]
            :if ([:typeof $mPos] != "nil") do={
                :local uStart -1
                :local p [:find $loginText "http" -1]
                :local guard 0
                :while (([:typeof $p] != "nil") && ($p < $mPos) && ($guard < 1000)) do={
                    :set uStart $p
                    :set p [:find $loginText "http" $p]
                    :set guard ($guard + 1)
                }
                :local uEnd [:len $loginText]
                :foreach c in={"\""; "'"; "<"; ">"; " "; "\r"; "\n"} do={
                    :local q [:find $loginText $c $mPos]
                    :if (([:typeof $q] != "nil") && ($q < $uEnd)) do={ :set uEnd $q }
                }
                :if ($uStart >= 0) do={ :set portalUrl [:pick $loginText $uStart $uEnd] }
            }
        }
        :if ([:len $portalUrl] = 0) do={
            :log error ("acme: api.json: no HM portal URL found in login.html, write " . $apiFile . " by hand")
            :set nonFatalErrors ($nonFatalErrors + 1)
        } else={
            :if ([:pick $portalUrl 0 8] != "https://") do={
                :log warning ("acme: api.json: portal URL is not https (" . [:pick $portalUrl 0 40] . "...), devices may ignore it")
            }
            :local apiNew ("{\n\"captive\": \$(if logged-in == 'yes')false\$(else)true\$(endif),\n\"user-portal-url\": \"" . $portalUrl . "\",\n\$(if session-timeout-secs != 0)\n\"seconds-remaining\": \$(session-timeout-secs),\n\$(endif)\n\$(if remain-bytes-total)\n\"bytes-remaining\": \$(remain-bytes-total),\n\$(endif)\n\"can-extend-session\": true\n}\n")
            :do {
                :if ([:len [/file find where name=$apiFile]] = 0) do={
                    /file add name=$apiFile contents=$apiNew
                } else={
                    /file set [/file find where name=$apiFile] contents=$apiNew
                }
            } on-error={}
            :local newIds [/file find where name=$apiFile]
            :if (([:len $newIds] = 1) && ([/file get [:pick $newIds 0] contents] = $apiNew)) do={
                :log info ("acme: api.json: " . $apiFile . " written from the HM template (portal " . [:pick $portalUrl 0 [:find $portalUrl "?"]] . ")")
            } else={
                :log error ("acme: api.json: could not write " . $apiFile . ", fix it by hand")
                :set nonFatalErrors ($nonFatalErrors + 1)
            }
        }
    }

    :if ($checkQuotes = true) do={
        :local apiId [:pick $apiIds 0]
        :local apiKey "\"user-portal-url\":"
        :local apiPos [:find $apiText $apiKey]
        :if ([:typeof $apiPos] = "nil") do={
            :log warning ("acme: api.json: no user-portal-url in " . $apiFile . ", left as is")
        } else={
            :local vStart ($apiPos + [:len $apiKey])
            :while ([:pick $apiText $vStart] = " ") do={ :set vStart ($vStart + 1) }
            :local urlCheck false
            :if ([:pick $apiText $vStart] = "\"") do={
                :log info ("acme: api.json: user-portal-url already quoted in " . $apiFile)
                :set urlCheck true
            } else={
                # end of the value = end of line, without the optional \r and the trailing comma
                :local vEnd [:find $apiText "\n" $vStart]
                :if ([:typeof $vEnd] = "nil") do={ :set vEnd [:len $apiText] }
                :if ([:pick $apiText ($vEnd - 1)] = "\r") do={ :set vEnd ($vEnd - 1) }
                :if ([:pick $apiText ($vEnd - 1)] = ",") do={ :set vEnd ($vEnd - 1) }
                :local apiNew ([:pick $apiText 0 $vStart] . "\"" . [:pick $apiText $vStart $vEnd] . "\"" . [:pick $apiText $vEnd [:len $apiText]])
                :do { /file set $apiId contents=$apiNew } on-error={}
                :if ([/file get $apiId contents] = $apiNew) do={
                    :log info ("acme: api.json: user-portal-url quoted in " . $apiFile)
                    :set apiText $apiNew
                    :set urlCheck true
                } else={
                    :log error ("acme: api.json: write failed for " . $apiFile . ", fix it by hand")
                    :set nonFatalErrors ($nonFatalErrors + 1)
                }
            }

            # URL check: a URL has no space (ex. "https: //host" sends phones to host "%20"), and should be https
            :if ($urlCheck = true) do={
                :local uOpen [:find $apiText "\"" ($apiPos + [:len $apiKey] - 1)]
                :local uRest [:pick $apiText ($uOpen + 1) [:len $apiText]]
                :local uLen [:find $uRest "\""]
                :if ([:typeof $uLen] = "nil") do={
                    :log error ("acme: api.json: user-portal-url has no closing quote in " . $apiFile . ", fix it by hand")
                    :set nonFatalErrors ($nonFatalErrors + 1)
                } else={
                    :local url [:pick $uRest 0 $uLen]
                    :if ([:typeof [:find $url " "]] != "nil") do={
                        :local clean ""
                        :for k from=0 to=([:len $url] - 1) do={
                            :local ch [:pick $url $k]
                            :if ($ch != " ") do={ :set clean ($clean . $ch) }
                        }
                        :local apiNew ([:pick $apiText 0 ($uOpen + 1)] . $clean . [:pick $uRest $uLen [:len $uRest]])
                        :do { /file set $apiId contents=$apiNew } on-error={}
                        :if ([/file get $apiId contents] = $apiNew) do={
                            :log warning ("acme: api.json: space(s) removed from user-portal-url in " . $apiFile . " (" . [:pick $clean 0 [:find $clean "?"]] . ")")
                            :set url $clean
                        } else={
                            :log error ("acme: api.json: user-portal-url contains spaces and could not be fixed in " . $apiFile . ", fix it by hand")
                            :set nonFatalErrors ($nonFatalErrors + 1)
                        }
                    }
                    :if ([:pick $url 0 8] != "https://") do={
                        :log warning ("acme: api.json: user-portal-url is not https (" . [:pick $url 0 40] . "...), devices may ignore it")
                    }
                }
            }
        }
    }
}

:log info ("acme: HotSpot login URL: https://" . $fqdn . "/login")
:foreach profileId in=$hmProfiles do={
    :log info ("acme: Login methods for profile " . [/ip hotspot profile get $profileId name] . ": " . [:tostr [/ip hotspot profile get $profileId login-by]])
}
:if ($nonFatalErrors = 0) do={
    :log info ("acme: ACME automatic configuration completed successfully for " . $fqdn)
} else={
    :log error ("acme: ACME automatic configuration completed with " . $nonFatalErrors . " error(s) for " . $fqdn . ": see the messages above")
}
