#!/bin/bash

UA_Browser="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/151.0.0.0 Safari/537.36";
CURL_OPTS=(--retry 2 --max-time 10 --retry-max-time 20)
DisneyCountryList='HK TW US JP SG AU TR CA CO NZ KR GB DE BR SE'
netname=`ip a | grep  'WARP\|wgcf' | awk 'NR==1 {print $2}' | cut -d':' -f1`
XRAYR_CONFIG="${XRAYR_CONFIG:-/etc/XrayR/config.yml}"
useNICNF='-4'; curlNF=(-4)
useNICDS='-4'; curlDS=(-4)
useNICYB='-4'; curlYB=(-4)
useNICAI='-4'; curlAI=(-4)
useNICGM='-4'; curlGM=(-4)
checkGemini=0

function Init_Routes() {
   local py_cmd=""
   if command -v python3 >/dev/null 2>&1 && python3 -c "" >/dev/null 2>&1; then
      py_cmd=python3
   elif command -v python >/dev/null 2>&1 && python -c "" >/dev/null 2>&1; then
      py_cmd=python
   else
      return 0
   fi
   [ -f "$XRAYR_CONFIG" ] || return 0

   local route_lines
   route_lines=$("$py_cmd" - "$XRAYR_CONFIG" <<'PYEOF' 2>/dev/null
from __future__ import print_function
import json, os, sys

cfg_path = sys.argv[1]
route_path = ""
outbound_path = ""
with open(cfg_path, "r") as f:
    for raw in f:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if "#" in line:
            line = line.split("#", 1)[0].strip()
        if line.startswith("RouteConfigPath:"):
            route_path = line.split(":", 1)[1].strip().strip("'\"")
        elif line.startswith("OutboundConfigPath:"):
            outbound_path = line.split(":", 1)[1].strip().strip("'\"")

if not route_path or not os.path.isfile(route_path):
    sys.exit(0)
if not outbound_path:
    outbound_path = os.path.join(os.path.dirname(cfg_path), "custom_outbound.json")

with open(route_path, "r") as f:
    rules = json.load(f).get("rules", [])

outbounds = {}
if os.path.isfile(outbound_path):
    with open(outbound_path, "r") as f:
        odata = json.load(f)
    olist = odata if isinstance(odata, list) else odata.get("outbounds", [])
    for ob in olist:
        tag = ob.get("tag")
        if tag:
            outbounds[tag] = ob

matchers = [
    ("NF", lambda d: "netflix" in d.lower()),
    ("DS", lambda d: "disney" in d.lower()),
    ("YB", lambda d: d == "geosite:google"),
    ("AI", lambda d: "openai" in d.lower()),
    ("GM", lambda d: "gemini" in d.lower()),
]

for svc, pred in matchers:
    tag = ""
    for rule in rules:
        domains = rule.get("domain") or []
        if any(pred(d) for d in domains):
            tag = rule.get("outboundTag", "")
            break
    if not tag:
        print("%s\t-4\t0\t" % svc)
        continue
    ob = outbounds.get(tag, {})
    proto = str(ob.get("protocol", "")).lower()
    servers = (ob.get("settings") or {}).get("servers") or []
    if proto == "socks" and servers:
        srv = servers[0]
        addr = str(srv.get("address", ""))
        port = srv.get("port", "")
        if addr and port != "":
            if ":" in addr and not addr.startswith("["):
                addr = "[%s]" % addr
            users = srv.get("users") or []
            u = users[0] if users else {}
            user = u.get("user", "")
            pwd = u.get("pass", "")
            proxy = "%s:%s@%s:%s" % (user, pwd, addr, port) if (user or pwd) else "%s:%s" % (addr, port)
            print("%s\t-S5\t1\t%s" % (svc, proxy))
            continue
    ds = str((ob.get("settings") or {}).get("domainStrategy", ""))
    label = "-6" if ("IPv6" in tag or ds == "UseIPv6") else "-4"
    print("%s\t%s\t1\t" % (svc, label))
PYEOF
   ) || return 0

   local svc label matched proxy
   while IFS=$'\t' read -r svc label matched proxy; do
      [ -n "$svc" ] || continue
      proxy=${proxy%$'\r'}
      local args=("$label")
      if [ "$label" = "-S5" ] && [ -n "$proxy" ]; then
         args=(--socks5-hostname "$proxy")
      elif [ "$label" = "-S5" ]; then
         label='-4'
         args=(-4)
      fi
      case "$svc" in
         NF) useNICNF="$label"; curlNF=("${args[@]}") ;;
         DS) useNICDS="$label"; curlDS=("${args[@]}") ;;
         YB) useNICYB="$label"; curlYB=("${args[@]}") ;;
         AI) useNICAI="$label"; curlAI=("${args[@]}") ;;
         GM) useNICGM="$label"; curlGM=("${args[@]}"); [ "$matched" = "1" ] && checkGemini=1 ;;
      esac
   done <<< "$route_lines"
}
Init_Routes

function Test_Netflix() {
   local tmpresult1=$(curl "${CURL_OPTS[@]}" "${curlNF[@]:-$useNICNF}" --user-agent "${UA_Browser}" -fsL "https://www.netflix.com/title/81280792" 2>&1)
   local tmpresult2=$(curl "${CURL_OPTS[@]}" "${curlNF[@]:-$useNICNF}" --user-agent "${UA_Browser}" -fsL "https://www.netflix.com/title/70143836" 2>&1)
   local result1=$(echo "$tmpresult1" | grep -oP '"metaData":\{[^}]*"isAvailable":\K(true|false)' | tail -n 1)
   local result2=$(echo "$tmpresult2" | grep -oP '"metaData":\{[^}]*"isAvailable":\K(true|false)' | tail -n 1)
   if [[ "$result1" == "false" ]] && [[ "$result2" == "false" ]]; then
      echo -n -e "\r Netflix$useNICNF: Originals Only \n"
      return 0
   elif [ -z "$result1" ] && [ -z "$result2" ]; then
      echo -n -e "\r Netflix$useNICNF: No \n"
      return 0
   elif [[ "$result1" == "true" ]]; then
      local region1=$(echo "$tmpresult1" | grep -oP '"requestCountry":\{[^}]*"id":"\K[A-Za-z]{2}' | tail -n 1)
      echo -n -e "\r Netflix$useNICNF: $region1 \n"
      return 1
   elif [[ "$result2" == "true" ]]; then
      local region2=$(echo "$tmpresult2" | grep -oP '"requestCountry":\{[^}]*"id":"\K[A-Za-z]{2}' | tail -n 1)
      echo -n -e "\r Netflix$useNICNF: $region2 \n"
      return 1
   else
      echo -n -e "\r Netflix$useNICNF: Failed (Network Connection) \n"
      return 0
   fi
}

function Test_Disney() {
   local python_cmd
   if command -v python3 &> /dev/null; then
      python_cmd=python3
   elif command -v python &> /dev/null; then
      python_cmd=python
   else
      echo -n -e "\r Disney$useNICDS: Failed (Python not found; install python3) \n"
      return 0
   fi
   local PreAssertion=$(curl "${CURL_OPTS[@]}" "${curlDS[@]:-$useNICDS}" --user-agent "${UA_Browser}" -s -X POST "https://disney.api.edge.bamgrid.com/devices" -H "authorization: Bearer ZGlzbmV5JmJyb3dzZXImMS4wLjA.Cu56AgSfBTDag5NiRA81oLHkDZfu5L3CKadnefEAY84" -H "content-type: application/json; charset=UTF-8" -d '{"deviceFamily":"browser","applicationRuntime":"chrome","deviceProfile":"windows","attributes":{}}' 2>&1)
   local assertion=$(echo $PreAssertion | "$python_cmd" -m json.tool 2> /dev/null | grep assertion | cut -f4 -d'"')
   local PreDisneyCookie=$(curl "${CURL_OPTS[@]}" "${curlDS[@]:-$useNICDS}" -s "https://raw.githubusercontent.com/lmc999/RegionRestrictionCheck/main/cookies" | sed -n '1p')
   local disneycookie=$(echo $PreDisneyCookie | sed "s/DISNEYASSERTION/${assertion}/g")
   local TokenContent=$(curl "${CURL_OPTS[@]}" "${curlDS[@]:-$useNICDS}" --user-agent "${UA_Browser}" -s -X POST "https://disney.api.edge.bamgrid.com/token" -H "authorization: Bearer ZGlzbmV5JmJyb3dzZXImMS4wLjA.Cu56AgSfBTDag5NiRA81oLHkDZfu5L3CKadnefEAY84" -d "$disneycookie")
   local isBanned=$(echo $TokenContent | "$python_cmd" -m json.tool 2> /dev/null | grep 'forbidden-location')
   local is403=$(echo $TokenContent | grep '403 ERROR')

   if [ -n "$isBanned" ] || [ -n "$is403" ];then
      echo -n -e "\r Disney$useNICDS: 403-No \n"
      return 0
   fi

   local fakecontent=$(curl "${CURL_OPTS[@]}" "${curlDS[@]:-$useNICDS}" -s "https://raw.githubusercontent.com/lmc999/RegionRestrictionCheck/main/cookies" | sed -n '8p')
   local refreshToken=$(echo $TokenContent | "$python_cmd" -m json.tool 2> /dev/null | grep 'refresh_token' | awk '{print $2}' | cut -f2 -d'"')
   local disneycontent=$(echo $fakecontent | sed "s/ILOVEDISNEY/${refreshToken}/g")
   local tmpresult=$(curl "${CURL_OPTS[@]}" "${curlDS[@]:-$useNICDS}" --user-agent "${UA_Browser}" -X POST -sSL "https://disney.api.edge.bamgrid.com/graph/v1/device/graphql" -H "authorization: ZGlzbmV5JmJyb3dzZXImMS4wLjA.Cu56AgSfBTDag5NiRA81oLHkDZfu5L3CKadnefEAY84" -d "$disneycontent" 2>&1)
   local previewcheck=$(curl "${CURL_OPTS[@]}" "${curlDS[@]:-$useNICDS}" -s -o /dev/null -L -w '%{url_effective}\n' "https://disneyplus.com" | grep preview)
   local isUnabailable=$(echo $previewcheck | grep 'unavailable')	

   if [[ "$tmpresult" == "curl"* ]];then
      echo -n -e "\r Disney$useNICDS: Failed (Network Connection) \n"
      return 0
   fi

   local region2=$(echo $tmpresult | "$python_cmd" -m json.tool 2> /dev/null | grep 'countryCode' | cut -f4 -d'"' | tail -n 1)
   local inSupportedLocation=$(echo $tmpresult | "$python_cmd" -m json.tool 2> /dev/null | grep 'inSupportedLocation' | awk '{print $2}' | cut -f1 -d',' | tail -n 1)
   if [ -n "$region2" ] && [[ "$inSupportedLocation" == "true" ]];then
      echo -n -e "\r Disney$useNICDS: $region2 \n"
      return 1
   elif [ -n "$region2" ] && [[ "$inSupportedLocation" == "false" ]] && [ -z "$isUnabailable" ];then
      echo -n -e "\r Disney$useNICDS: $region2 Soon \n"
      return 1
   elif [ -n "$region2" ] && [ -n "$isUnabailable" ];then
      echo -n -e "\r Disney$useNICDS: No \n"
      return 0
   elif [ -z "$region2" ];then
      echo -n -e "\r Disney$useNICDS: No \n"
      return 0
   else
      echo -n -e "\r Disney$useNICDS: Failed \n"
      return 0
   fi
}

function Test_Google() {
   local GG_result=$(curl "${CURL_OPTS[@]}" "${curlYB[@]:-$useNICYB}" --user-agent "${UA_Browser}" -sSL -H "Accept-Language: en" -b "YSC=ZyA1G52eg5M; VISITOR_PRIVACY_METADATA=CgJERRIA; CONSENT=PENDING+115; SOCS=CAISOAgDEitib3FfaWRlbnRpdHlmcm9udGVuZHVpc2VydmVyXzIwMjMwOTE3LjA5X3AwGgV6aC1DTiACGgYIgI-uqAY; GPS=1; VISITOR_INFO1_LIVE=H3oPP45EiqU; PREF=f4=4000000&tz=Asia.Shanghai" "https://www.youtube.com/premium" 2>&1)
   if [[ "$GG_result" == "curl"* ]] || [ -z "$GG_result" ]; then
      echo -n -e "\r Google$useNICYB: Failed(Network Connection) \n"
      return 0
   fi
   local isCN=$(echo "$GG_result" | grep 'www.google.cn')
   if [ -n "$isCN" ]; then
      echo -n -e "\r Google$useNICYB: No(CN) \n"
      return 0
   fi
   local isNotAvailable=$(echo "$GG_result" | grep -i 'Premium is not available in your country')
   # local region=$(echo $GG_result | grep "countryCode" | sed 's/.*"countryCode"//' | cut -f2 -d'"')
   # local isAvailable=$(echo $GG_result | egrep '/month|/.month')
   local region=$(echo "$GG_result" | grep -woP '"INNERTUBE_CONTEXT_GL"\s{0,}:\s{0,}"\K[^"]+' | tail -n 1)
   # local isAvailable=$(echo $GG_result | grep -i 'ad-free')
   if [ -n "$isNotAvailable" ]; then
      echo -n -e "\r Google$useNICYB: No($region) \n"
      return 0
   elif [ -n "$region" ]; then
      echo -n -e "\r Google$useNICYB: $region \n"
      return 1
   else
      echo -n -e "\r Google$useNICYB: Failed \n"
      return 0
   fi
}

function Test_Openai() {
   local result1=$(curl "${CURL_OPTS[@]}" "${curlAI[@]:-$useNICAI}" -sS "https://chat.openai.com/auth/login" | egrep 'you have been blocked|If you are using a VPN')
   # local result2=$(curl "${CURL_OPTS[@]}" $useNICAI -sI "https://chat.openai.com/auth/login" | grep 'HTTP/2 200')
   local result3=$(curl "${CURL_OPTS[@]}" "${curlAI[@]:-$useNICAI}" -fsL --write-out %{http_code} --output /dev/null "https://chat.openai.com/public-api/conversation_limit" 2>&1)
   local region=$(curl "${CURL_OPTS[@]}" "${curlAI[@]:-$useNICAI}" -sS https://chat.openai.com/cdn-cgi/trace | grep "loc=" | awk -F= '{print $2}' | tail -n 1)
   # if [ -z "$result1" ] && [ -n "$result2" ] && [ "$result3" != "403" ]; then
   if [ -z "$result1" ] ; then
      echo -n -e "\r OpenAI$useNICAI: $region \n"
      return 1
   else
      echo -n -e "\r OpenAI$useNICAI: BLOCKED!"
      return 0
   fi
}

function Test_Gemini() {
   local cj=$(mktemp)
   local tmpresult=$(curl "${CURL_OPTS[@]}" "${curlGM[@]:-$useNICGM}" -c "$cj" -b "$cj" --user-agent "${UA_Browser}" -sSL "https://gemini.google.com" 2>&1)
   rm -f "$cj"
   if [[ "$tmpresult" == *"curl: (47)"* ]] || [[ "$tmpresult" == *"redirects followed"* ]]; then
      echo -n -e "\r Gemini$useNICGM: CAPTCHA \n"
      return 0
   fi
   if [[ "$tmpresult" == "curl"* ]] || [ -z "$tmpresult" ]; then
      echo -n -e "\r Gemini$useNICGM: Failed(Network Connection) \n"
      return 0
   fi
   # 45631641 removed from live HTML (2026-12); prefer country code and keep 45617354/45631641 fallback.
   local countrycode=$(echo "$tmpresult" | grep -o ',2,1,200,"[A-Z]\{3\}"' | sed 's/,2,1,200,"//;s/"//' | tail -n 1)
   if [ -n "$countrycode" ]; then
      if [[ "$countrycode" =~ ^(CHN|MAC|RUS|BLR|IRN|PRK|SYR|CUB|AFG)$ ]]; then
         echo -n -e "\r Gemini$useNICGM: No($countrycode) \n"
         return 0
      fi
      echo -n -e "\r Gemini$useNICGM: $countrycode \n"
      return 1
   elif echo "$tmpresult" | grep -qiE 'sorry/index|unusual traffic'; then
      echo -n -e "\r Gemini$useNICGM: CAPTCHA \n"
      return 0
   elif echo "$tmpresult" | grep -qE '(45631641|45617354)(,null,|\\?":)true'; then
      echo -n -e "\r Gemini$useNICGM: Yes \n"
      return 1
   else
      echo -n -e "\r Gemini$useNICGM: No \n"
      return 0
   fi
}

function Loop() {
   local max_retries=30
   local i=1

   if [[ "$netname" != "wgcf" ]] && [[ "$netname" != "WARP" ]] && [[ "$netname" != "CloudflareWARP" ]]; then
      Test_Netflix
      Test_Google
      Test_Disney
      Test_Openai
      [ "$checkGemini" -eq 1 ] && Test_Gemini
      return 0
   fi

   while [ $i -le $max_retries ]; do
      Test_Netflix > /dev/null 2>&1
      local res_nf=$?
      Test_Google > /dev/null 2>&1
      local res_google=$?
      Test_Disney > /dev/null 2>&1
      local res_disney=$?

      if [ $((res_nf + res_google + res_disney)) -eq 3 ]; then
         if [ $i -gt 1 ]; then
            echo -n -e "\r ip失效.更新$((i - 1))次\n"
         fi
         Test_Netflix
         Test_Google
         Test_Disney
         Test_Openai
         [ "$checkGemini" -eq 1 ] && Test_Gemini
         break
      else
         # 切换 IP
         if [[ ${netname} == "wgcf" ]]; then systemctl restart wg-quick@wgcf
         elif [[ ${netname} == "WARP" ]]; then systemctl restart warp-go
         elif [[ ${netname} == "CloudflareWARP" ]]; then systemctl restart warp-svc
         fi

         sleep 3
         ((i++))
      fi
      
   done

   if [ $i -gt $max_retries ]; then
      echo -n -e "\r 老子抓不到ip了,躺平吧 \n"
   fi
   
   
}


if [ "$1" = "nf" ];then
   Test_Netflix
elif [ "$1" = "disney" ];then
   Test_Disney
elif [ "$1" = "google" ];then
   Test_Google
elif [ "$1" = "openai" ];then
   Test_Openai
elif [ "$1" = "gemini" ];then
   Test_Gemini
elif [ "$1" = "loop" ];then
   Loop
else
   Test_Netflix
   Test_Disney
   Test_Google
   Test_Openai
   [ "$checkGemini" -eq 1 ] && Test_Gemini
fi
