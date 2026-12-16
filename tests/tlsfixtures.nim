#                Chronos Test Suite
#            (c) Copyright 2019-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

## TLS test certificates and keys, shared by the test suites.

import ../chronos/config

# To create self-signed certificate and key you can use openssl
# openssl req -new -x509 -sha256 -newkey rsa:2048 -nodes \
# -keyout example-com.key.pem -days 3650 -out example-com.cert.pem
#
# To create EC (P-256) self-signed certificate and key:
# openssl ecparam -genkey -name prime256v1 | \
# openssl pkcs8 -topk8 -nocrypt -outform PEM > ec.key.pem
# openssl req -new -x509 -sha256 -key ec.key.pem -days 3650 -out ec.cert.pem

const SelfSignedRsaKey* = """
-----BEGIN PRIVATE KEY-----
MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQCn7tXGLKMIMzOG
tVzUixax1/ftlSLcpEAkZMORuiCCnYjtIJhGZdzRFZC8fBlfAJZpLIAOfX2L2f1J
ZuwpwDkOIvNqKMBrl5Mvkl5azPT0rtnjuwrcqN5NFtbmZPKFYvbjex2aXGqjl5MW
nQIs/ZA++DVEXmaN9oDxcZsvRMDKfrGQf9iLeoVL47Gx9KpqNqD/JLIn4LpieumV
yYidm6ukTOqHRvrWm36y6VvKW4TE97THacULmkeahtTf8zDJbbh4EO+gifgwgJ2W
BUS0+5hMcWu8111mXmanlOVlcoW8fH8RmPjL1eK1Z3j3SVHEf7oWZtIVW5gGA0jQ
nfA4K51RAgMBAAECggEANZ7/R13tWKrwouy6DWuz/WlWUtgx333atUQvZhKmWs5u
cDjeJmxUC7b1FhoSB9GqNT7uTLIpKkSaqZthgRtNnIPwcU890Zz+dEwqMJgNByvl
it+oYjjRco/+YmaNQaYN6yjelPE5Y678WlYb4b29Fz4t0/zIhj/VgEKkKH2tiXpS
TIicoM7pSOscEUfaW3yp5bS5QwNU6/AaF1wws0feBACd19ZkcdPvr52jopbhxlXw
h3XTV/vXIJd5zWGp0h/Jbd4xcD4MVo2GjfkeORKY6SjDaNzt8OGtePcKnnbUVu8b
2XlDxukhDQXqJ3g0sHz47mhvo4JeIM+FgymRm+3QmQKBgQDTawrEA3Zy9WvucaC7
Zah02oE9nuvpF12lZ7WJh7+tZ/1ss+Fm7YspEKaUiEk7nn1CAVFtem4X4YCXTBiC
Oqq/o+ipv1yTur0ae6m4pwLm5wcMWBh3H5zjfQTfrClNN8yjWv8u3/sq8KesHPnT
R92/sMAptAChPgTzQphWbxFiYwKBgQDLWFaBqXfZYVnTyUvKX8GorS6jGWc6Eh4l
lAFA+2EBWDICrUxsDPoZjEXrWCixdqLhyehaI3KEFIx2bcPv6X2c7yx3IG5lA/Gx
TZiKlY74c6jOTstkdLW9RJbg1VUHUVZMf/Owt802YmEfUI5S5v7jFmKW6VG+io+K
+5KYeHD1uwKBgQDMf53KPA82422jFwYCPjLT1QduM2q97HwIomhWv5gIg63+l4BP
rzYMYq6+vZUYthUy41OAMgyLzPQ1ZMXQMi83b7R9fTxvKRIBq9xfYCzObGnE5vHD
SDDZWvR75muM5Yxr9nkfPkgVIPMO6Hg+hiVYZf96V0LEtNjU9HWmJYkLQQKBgQCQ
ULGUdGHKtXy7AjH3/t3CiKaAupa4cANVSCVbqQy/l4hmvfdu+AbH+vXkgTzgNgKD
nHh7AI1Vj//gTSayLlQn/Nbh9PJkXtg5rYiFUn+VdQBo6yMOuIYDPZqXFtCx0Nge
kvCwisHpxwiG4PUhgS+Em259DDonsM8PJFx2OYRx4QKBgEQpGhg71Oi9MhPJshN7
dYTowaMS5eLTk2264ARaY+hAIV7fgvUa+5bgTVaWL+Cfs33hi4sMRqlEwsmfds2T
cnQiJ4cU20Euldfwa5FLnk6LaWdOyzYt/ICBJnKFRwfCUbS4Bu5rtMEM+3t0wxnJ
IgaD04WhoL9EX0Qo3DC1+0kG
-----END PRIVATE KEY-----
"""

# This SSL certificate will expire 13 October 2030.
const SelfSignedRsaCert* = """
-----BEGIN CERTIFICATE-----
MIIDnzCCAoegAwIBAgIUUdcusjDd3XQi3FPM8urdFG3qI+8wDQYJKoZIhvcNAQEL
BQAwXzELMAkGA1UEBhMCQVUxEzARBgNVBAgMClNvbWUtU3RhdGUxITAfBgNVBAoM
GEludGVybmV0IFdpZGdpdHMgUHR5IEx0ZDEYMBYGA1UEAwwPMTI3LjAuMC4xOjQz
ODA4MB4XDTIwMTAxMjIxNDUwMVoXDTMwMTAxMDIxNDUwMVowXzELMAkGA1UEBhMC
QVUxEzARBgNVBAgMClNvbWUtU3RhdGUxITAfBgNVBAoMGEludGVybmV0IFdpZGdp
dHMgUHR5IEx0ZDEYMBYGA1UEAwwPMTI3LjAuMC4xOjQzODA4MIIBIjANBgkqhkiG
9w0BAQEFAAOCAQ8AMIIBCgKCAQEAp+7VxiyjCDMzhrVc1IsWsdf37ZUi3KRAJGTD
kboggp2I7SCYRmXc0RWQvHwZXwCWaSyADn19i9n9SWbsKcA5DiLzaijAa5eTL5Je
Wsz09K7Z47sK3KjeTRbW5mTyhWL243sdmlxqo5eTFp0CLP2QPvg1RF5mjfaA8XGb
L0TAyn6xkH/Yi3qFS+OxsfSqajag/ySyJ+C6YnrplcmInZurpEzqh0b61pt+sulb
yluExPe0x2nFC5pHmobU3/MwyW24eBDvoIn4MICdlgVEtPuYTHFrvNddZl5mp5Tl
ZXKFvHx/EZj4y9XitWd490lRxH+6FmbSFVuYBgNI0J3wOCudUQIDAQABo1MwUTAd
BgNVHQ4EFgQUBKha84woY5WkFxKw7qx1cONg1H8wHwYDVR0jBBgwFoAUBKha84wo
Y5WkFxKw7qx1cONg1H8wDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOC
AQEAHZMYt9Ry+Xj3vTbzpGFQzYQVTJlfJWSN6eWNOivRFQE5io9kOBEe5noa8aLo
dLkw6ztxRP2QRJmlhGCO9/HwS17ckrkgZp3EC2LFnzxcBmoZu+owfxOT1KqpO52O
IKOl8eVohi1pEicE4dtTJVcpI7VCMovnXUhzx1Ci4Vibns4a6H+BQa19a1JSpifN
tO8U5jkjJ8Jprs/VPFhJj2O3di53oDHaYSE5eOrm2ZO14KFHSk9cGcOGmcYkUv8B
nV5vnGadH5Lvfxb/BCpuONabeRdOxMt9u9yQ89vNpxFtRdZDCpGKZBCfmUP+5m3m
N8r5CwGcIX/XPC3lKazzbZ8baA==
-----END CERTIFICATE-----
"""

const SelfSignedRsaKey2* = """
-----BEGIN PRIVATE KEY-----
MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQDVllWKY+YCjBNY
FZNtAHgTfZ8B5ONBMGKrwvP25ka7VAj2uowYYog0CAh+s3I1he3yIrNIbAqbdx/b
y2fTJOgLInj+cLBPdt0ws72qqaUWinj39veWigJScPsQC2xel+dNEOv0spakyQDF
UmM3QoZA0B0hiuX+0pdnH/aJ/wU7+kpgPXp7ZEm/rrItDkU8mSbg8cHiEpDzh3gf
m17vxg7RfkUk9iZ1FauybcZec9fgioglobWnBui9gbzod5z3bhXM5h6DBO4tE4ay
S/+RMc9jBrdyj9McvySzJD0ca1FUDx+bPhr//DH+ZdKujbpnSTo6MYGzGR2OjDOR
RAJKBuAdAgMBAAECggEAL9lgDILY0pVC+CbNQkwqmmM4Lhpy9vW6BTTFpvhrvCfV
YkDkhcn9LXrnPEtDOM5qQiaX94+MyMtlLb5h4iGQgn4UkRv5w7OjVffOc99Rhr06
4IJJcUY1wvZgqHWGr6JkRRWXZthje0M0kwAkDgsvPHHjNNKDOBVBqe61MrEZIRhG
q0XUAIaFHXqyNzPjBkAxHWCpiMf1jXBC/1gAoCG6/rCjR4FwpE0w8vHkEEV9y6uZ
j9A1oHPbwWT4Yc55Kr5eraOB6eSNsh9sGNJZOlIYfjiB9K6heeYrRAUz9Ah+w/ZE
MX565mCgnTcc5HuYelaoQGdjvnzuZgHQ69Zhv04sQQKBgQDuLN+BZa75H7bDZb0u
CvHvDaCLKDztj58t0RoGd1R5JNrGbHqgV1kymDkqGQOikDDi7dKk35yz7JgKYjHH
W/XOIn8leY/hZXqMHmpXoYo/eiOIu87JVV1cknLTFAIxwgr1VeXiPll4dSKdQznl
WkPUDPqPkb060SpnogocPmqYNQKBgQDlkmLnFZgz2t8kw1/Wd8u0tjzDM9zZ3y91
LAid+CQc5zI6rn8UDWJFR32L4Napss5goj5+TWeNZ9Q4P1yfxxGXEgpb4F5+l5fk
2Qawm5aifcawPrZUXLZ3kZFMBVWCz1bYbdHrmmmELw1CQmnR8sbulHGiRiwzCPtt
45dCiHS1SQKBgAzCfKra/re7+jeXoL3xuipbaYlq+3CirB1xQVqtU+o1jj7pGtyy
MUYjn5RgyLAR13ygzxMkI6oD99U+k3ohtBZ6BKPGUm352Mne60WMkvJ5oaO2pApn
N1w5QEuMm918jse79VfcjUCFzffs3RIrdszKcTX10dRv1jy9EpuWwHEtAoGBAJ6c
5XiDkwVA06uy0SR84GGbB6BW1OAzM7bhFZMPPuQ5WJrytRpFpP/4xOVAExBsWeqq
LkNVd5ZbhmTWYkiCYcTe0glom+EbG/che13KIelivURID/F5nRg/mwPLK6mVV4tx
VPhTV1Pcrmx5NmO4OXndViWoFiGsswrZlEiDvx8BAoGBAOGgIVpOt1KhlSxzpmM1
rsuE0cJNlRGEuIOmhvCq43PBEso2MgZFV+qoS1+GmeDHH+ARFWnGppOdZZR160d4
S1lcvzu66e4v8747og4QYRJyNfLNlOzuemLB/9QC/UArX6IWIpGgq8NPuj3KDYKQ
+UrjQ3In7R6YQnucK9fy/fdI
-----END PRIVATE KEY-----
"""

# This SSL certificate will expire April 3 2046.
const SelfSignedRsaCert2* = """
-----BEGIN CERTIFICATE-----
MIIDrzCCApegAwIBAgIUaRmvDOkSWBhRABcd6u9Cc2HCY/QwDQYJKoZIhvcNAQEL
BQAwZzELMAkGA1UEBhMCQVUxEzARBgNVBAgMClNvbWUtU3RhdGUxITAfBgNVBAoM
GEludGVybmV0IFdpZGdpdHMgUHR5IEx0ZDEgMB4GA1UEAwwXY2hyb25vcy1zZXJ2
ZXItdGVzdC5jb20wHhcNMjYwNDA4MTAxOTE0WhcNNDYwNDAzMTAxOTE0WjBnMQsw
CQYDVQQGEwJBVTETMBEGA1UECAwKU29tZS1TdGF0ZTEhMB8GA1UECgwYSW50ZXJu
ZXQgV2lkZ2l0cyBQdHkgTHRkMSAwHgYDVQQDDBdjaHJvbm9zLXNlcnZlci10ZXN0
LmNvbTCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBANWWVYpj5gKME1gV
k20AeBN9nwHk40EwYqvC8/bmRrtUCPa6jBhiiDQICH6zcjWF7fIis0hsCpt3H9vL
Z9Mk6AsieP5wsE923TCzvaqppRaKePf295aKAlJw+xALbF6X500Q6/SylqTJAMVS
YzdChkDQHSGK5f7Sl2cf9on/BTv6SmA9entkSb+usi0ORTyZJuDxweISkPOHeB+b
Xu/GDtF+RST2JnUVq7Jtxl5z1+CKiCWhtacG6L2BvOh3nPduFczmHoME7i0ThrJL
/5Exz2MGt3KP0xy/JLMkPRxrUVQPH5s+Gv/8Mf5l0q6NumdJOjoxgbMZHY6MM5FE
AkoG4B0CAwEAAaNTMFEwHQYDVR0OBBYEFBc7U60NfyXJcL7if2E8Ogcw6e2aMB8G
A1UdIwQYMBaAFBc7U60NfyXJcL7if2E8Ogcw6e2aMA8GA1UdEwEB/wQFMAMBAf8w
DQYJKoZIhvcNAQELBQADggEBALcP+zZPzkVtzuMZF1KK6R/bWZ39MUCwoAxR+SYg
+c9BtNOnIee2P9k5DehUAFnH9j+txG5p4LYkuedbpYeq1EEbLXXatL739xpbHqL1
RbWnPo6grAxiBPalgPR0Sti/vpzxfGfVD++VCgM80s2FNOdjieIFDhtuQr+HbzFX
NXq+JQUI2a7Ol4pgj7gp9K1I1PjjRjYrUq+xkO2445H+zuiI1GUj3SfbSqF2cZcf
cJ3KsbbS6BGOtIpVQOmTtz0H6oZDikwnrTfzMsBoc4x/TnGfFtVe1Fnaz6A47ne9
RDRrJe3ArYBM/DsrTq5qrSVPBSevknbpG77hDMeZh4FXsac=
-----END CERTIFICATE-----
"""

# This SSL EC certificate will expire 31 March 2036.
const SelfSignedEcKey* = """
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgC9VcD8axNnS+wzKg
Ng62Lb3LmOiLcUHt7yOS7pY/isyhRANCAARqirbb0fF2B7hLtXUNWFhE49OtAb9X
QrDOboBNumfzsE/kxgaQ3/T7EQAaaXMOVLRFtOKdLBOEsx51wZJZEICU
-----END PRIVATE KEY-----
"""

const SelfSignedEcCert* = """
-----BEGIN CERTIFICATE-----
MIICEzCCAbmgAwIBAgIUHYNpklhNSMzLR3zBV4jDbwCX/NgwCgYIKoZIzj0EAwIw
XzELMAkGA1UEBhMCQVUxEzARBgNVBAgMClNvbWUtU3RhdGUxITAfBgNVBAoMGElu
dGVybmV0IFdpZGdpdHMgUHR5IEx0ZDEYMBYGA1UEAwwPMTI3LjAuMC4xOjQzODA4
MB4XDTI2MDQwMzA0NTc1MVoXDTM2MDMzMTA0NTc1MVowXzELMAkGA1UEBhMCQVUx
EzARBgNVBAgMClNvbWUtU3RhdGUxITAfBgNVBAoMGEludGVybmV0IFdpZGdpdHMg
UHR5IEx0ZDEYMBYGA1UEAwwPMTI3LjAuMC4xOjQzODA4MFkwEwYHKoZIzj0CAQYI
KoZIzj0DAQcDQgAEaoq229Hxdge4S7V1DVhYROPTrQG/V0Kwzm6ATbpn87BP5MYG
kN/0+xEAGmlzDlS0RbTinSwThLMedcGSWRCAlKNTMFEwHQYDVR0OBBYEFOy8CFwI
iU3eg8xtAMrHJFmX59bcMB8GA1UdIwQYMBaAFOy8CFwIiU3eg8xtAMrHJFmX59bc
MA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDSAAwRQIhAPJKbWOf7MWgfCky
vf85DkBfIBMo2PM8WrgJYYSRkMmqAiBOcPebl59ZX11s4OhNa9BETOuCIE6kVtNm
GaLrNaHO6A==
-----END CERTIFICATE-----
"""

# The three certificates below were created with OpenSSL 4.1:
#
# openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out san.key.pem
# openssl req -new -x509 -sha256 -key san.key.pem -days 3650 \
#   -subj "/CN=chronos-cn-ignored.com" \
#   -addext "subjectAltName=DNS:chronos-san-test.com" -out san.cert.pem
#
# openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out p384.key.pem
# openssl req -new -x509 -sha384 -key p384.key.pem -days 3650 \
#   -subj "/CN=chronos-p384-test.com" -out p384.cert.pem
#
# openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out expired.key.pem
# openssl req -new -x509 -sha256 -key expired.key.pem \
#   -not_before 20200101000000Z -not_after 20200102000000Z \
#   -subj "/CN=chronos-expired-test.com" -out expired.cert.pem

# Common name `chronos-cn-ignored.com`, subjectAltName `chronos-san-test.com`.
const SanEcKey* = """
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgdSThAMy6noljBMdZ
F2TxfzdRdeWUeZKrEWrK/GbFM6uhRANCAAQzCFZE0eFyvPN7kzYLuFflpPATSYG0
uHRKbZb20haA2J7KDgnDP0wsNlItKeLFQgzYqOOjuKBTngj6LSbrhHtf
-----END PRIVATE KEY-----
"""

const SanEcCert* = """
-----BEGIN CERTIFICATE-----
MIIBlzCCAT2gAwIBAgIUPGwbJh3h5FDIgW+KdMXnEbJLzzYwCgYIKoZIzj0EAwIw
ITEfMB0GA1UEAwwWY2hyb25vcy1jbi1pZ25vcmVkLmNvbTAeFw0yNjEyMTQyMzM5
NDRaFw0zNjEyMTEyMzM5NDRaMCExHzAdBgNVBAMMFmNocm9ub3MtY24taWdub3Jl
ZC5jb20wWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAAQzCFZE0eFyvPN7kzYLuFfl
pPATSYG0uHRKbZb20haA2J7KDgnDP0wsNlItKeLFQgzYqOOjuKBTngj6LSbrhHtf
o1MwUTAdBgNVHQ4EFgQUYPJyHs4fktftHMTl1RTMf2DaggcwDwYDVR0TAQH/BAUw
AwEB/zAfBgNVHREEGDAWghRjaHJvbm9zLXNhbi10ZXN0LmNvbTAKBggqhkjOPQQD
AgNIADBFAiBrfXjvj0Srjts+cdEINzvWTxqvw5qRP3agV85TMRYGxwIhAOgp2jzf
t7safXDucXGC0w0csvQM3ehSIziAIo3Bv6bm
-----END CERTIFICATE-----
"""

# P-384 key and certificate, common name `chronos-p384-test.com`.
const P384EcKey* = """
-----BEGIN PRIVATE KEY-----
MIG2AgEAMBAGByqGSM49AgEGBSuBBAAiBIGeMIGbAgEBBDA/H6u8X+cnh3YtmgNU
SBN/heOxin1CabSHhI5s8Mzn8fHhb77Ie5siRQdbUAXy6bOhZANiAARV9idKkbiy
XaKR+gUBYR5YoqVmdmqICMG6OWukloR+Qd4IcwMAmA8W1fSya18huShccyscLgzG
SPnJgVkIaBkl1Wk1EIFEw9htBjlTi3oqkH4EF50+/0WhE7tayqSnhOY=
-----END PRIVATE KEY-----
"""

const P384EcCert* = """
-----BEGIN CERTIFICATE-----
MIIBsjCCATegAwIBAgIUDFVNmj+ykzl0kll4uV4x8cVFVLIwCgYIKoZIzj0EAwMw
IDEeMBwGA1UEAwwVY2hyb25vcy1wMzg0LXRlc3QuY29tMB4XDTI2MTIxNDIzMzk0
NFoXDTM2MTIxMTIzMzk0NFowIDEeMBwGA1UEAwwVY2hyb25vcy1wMzg0LXRlc3Qu
Y29tMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEVfYnSpG4sl2ikfoFAWEeWKKlZnZq
iAjBujlrpJaEfkHeCHMDAJgPFtX0smtfIbkoXHMrHC4Mxkj5yYFZCGgZJdVpNRCB
RMPYbQY5U4t6KpB+BBedPv9FoRO7Wsqkp4TmozIwMDAdBgNVHQ4EFgQU6BvSrNoO
al/+K1ujGynp6Ri1VjAwDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAwNpADBm
AjEAhO4GEccTfORw/TaoyM+rGD6XYrxtA+wsQoyx7yEx7TAVvWiXhmkvGACu7j4h
tuaNAjEA6HwjgCecL96dDhcj3ns1VrgY9HTxLFZkHecbNkC6tfhOvNWScQ6XDvuV
RU3Jl36M
-----END CERTIFICATE-----
"""

# Valid for one day in January 2020, common name `chronos-expired-test.com`.
const ExpiredEcKey* = """
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgRC33yNOiS+plk2HX
gFnqGB3pAQPGoodZCoH2WBsdFtGhRANCAAQmb/TYQIFayz5ihXJk5ilYhFlWeIQv
3Y/YSspywEcuKRLNGzrPd7eJT33jTN+CXY3rqcIFkOjByqOprMOgxsYY
-----END PRIVATE KEY-----
"""

const ExpiredEcCert* = """
-----BEGIN CERTIFICATE-----
MIIBezCCASCgAwIBAgIUJdba1SD+9wPN8WdpSQRZB0JrLuIwCgYIKoZIzj0EAwIw
IzEhMB8GA1UEAwwYY2hyb25vcy1leHBpcmVkLXRlc3QuY29tMB4XDTIwMDEwMTAw
MDAwMFoXDTIwMDEwMjAwMDAwMFowIzEhMB8GA1UEAwwYY2hyb25vcy1leHBpcmVk
LXRlc3QuY29tMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEJm/02ECBWss+YoVy
ZOYpWIRZVniEL92P2ErKcsBHLikSzRs6z3e3iU9940zfgl2N66nCBZDowcqjqazD
oMbGGKMyMDAwHQYDVR0OBBYEFNof+gJQxwN8yB7r4OO6VIR/wV69MA8GA1UdEwEB
/wQFMAMBAf8wCgYIKoZIzj0EAwIDSQAwRgIhAPXKr/X7ZSU8GRouEbyZMDo6hhm3
5ZUOgj4v0uElkv2MAiEA5f4aQRe0GeC20FOcUQRU9fZngmJpNrzbNt0t4g8aLoE=
-----END CERTIFICATE-----
"""

# Root CA and signed non-CA leaf certificate, created with OpenSSL 4.1:
#
# openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out chain.root.key.pem
# openssl req -new -x509 -sha256 -key chain.root.key.pem -days 3650 \
#   -subj "/CN=Chronos Test Root CA" \
#   -addext "basicConstraints=critical,CA:TRUE" \
#   -addext "keyUsage=critical,keyCertSign,cRLSign" \
#   -out chain.root.cert.pem
# openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out chain.leaf.key.pem
# openssl req -new -sha256 -key chain.leaf.key.pem \
#   -subj "/CN=chronos-chain-test.com" -out chain.leaf.csr.pem
# openssl x509 -req -in chain.leaf.csr.pem -CA chain.root.cert.pem \
#   -CAkey chain.root.key.pem -CAcreateserial -sha256 -days 3650 \
#   -extfile <(printf "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth,clientAuth\nsubjectAltName=DNS:chronos-chain-test.com\n") \
#   -out chain.leaf.cert.pem

# EC P-256 root CA (`CA:TRUE`).
const ChainRootEcCert* = """
-----BEGIN CERTIFICATE-----
MIIBgjCCASigAwIBAgIULB6tzmQw05CTd0r9anhHn4JS3mAwCgYIKoZIzj0EAwIw
HzEdMBsGA1UEAwwUQ2hyb25vcyBUZXN0IFJvb3QgQ0EwHhcNMjYxMjE1MTY1MTQ3
WhcNMzYxMjEyMTY1MTQ3WjAfMR0wGwYDVQQDDBRDaHJvbm9zIFRlc3QgUm9vdCBD
QTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABK1Nifu110niaOBdUSlIvkYGepPG
40o4bhixN7puICarQQ12MSHvGVnAaYCPNATX/0KzjNEeMDI49YPu3JL8yp6jQjBA
MB0GA1UdDgQWBBTfbdFTm2qKPbHVXXEFJcWsem7N1DAPBgNVHRMBAf8EBTADAQH/
MA4GA1UdDwEB/wQEAwIBBjAKBggqhkjOPQQDAgNIADBFAiEAm4hBPrdO8I+ycBis
eLV2GTceYTRF2coRLV2ok1//VAACIDWgr3uR3ijaaiIa6mtI91gHsva0i14Dyy71
Euu4xEif
-----END CERTIFICATE-----
"""

# EC P-256 leaf key and certificate signed by `ChainRootEcCert` (`CA:FALSE`,
# subjectAltName `chronos-chain-test.com`).
const ChainLeafEcKey* = """
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgJdzCAVGDRYueG7BT
PeeWn0yGBY7/vathR+CdKBcsA/GhRANCAAT115jc+ejj5HFTSNOp1KLQvIndeV6e
WhhvPtkxzb6eJoOKJ9ORgR7JibLIfdoZJtb0XbNV4WR7S7BuxFUJEXjo
-----END PRIVATE KEY-----
"""

const ChainLeafEcCert* = """
-----BEGIN CERTIFICATE-----
MIIBozCCAUqgAwIBAgIUcX1I+ieWwutKglcA9WFaqpESBtkwCgYIKoZIzj0EAwIw
HzEdMBsGA1UEAwwUQ2hyb25vcyBUZXN0IFJvb3QgQ0EwHhcNMjYxMjE1MTY1MTQ3
WhcNMzYxMjEyMTY1MTQ3WjAhMR8wHQYDVQQDDBZjaHJvbm9zLWNoYWluLXRlc3Qu
Y29tMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE9deY3Pno4+RxU0jTqdSi0LyJ
3XlenloYbz7ZMc2+niaDiifTkYEeyYmyyH3aGSbW9F2zVeFke0uwbsRVCRF46KNi
MGAwDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwHQYDVR0lBBYwFAYIKwYB
BQUHAwEGCCsGAQUFBwMCMCEGA1UdEQQaMBiCFmNocm9ub3MtY2hhaW4tdGVzdC5j
b20wCgYIKoZIzj0EAwIDRwAwRAIgTVJRgYJv1QsVSciu2YfdO8FSYuLOgXi2uZTv
b3bvpYYCIE8zm2kcWQB7FLbuqZNMEgwbjZoJy6qKlC6rcHsxHyA1
-----END CERTIFICATE-----
"""

when not chronosBoringSSL:
  # `SelfSignedRsaCert` and `SelfSignedEcCert` once more, as BearSSL trust
  # anchors made with `brssl ta`. The BearSSL backend takes trust anchors in
  # this form only.
  import bearssl/x509

  let SelfSignedTrustAnchors* {.importc: "SelfSignedTAs".}:
    array[1, X509TrustAnchor]
  let SelfSignedEcTrustAnchors* {.importc: "SelfSignedEcTAs".}:
    array[1, X509TrustAnchor]
  {.compile: "testasyncstream.c".}
