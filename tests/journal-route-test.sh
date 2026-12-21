#!/bin/bash
# compose/config.alloy 의 journald 두 갈래(journal_security / journal_limit) 조건이 짝이 맞는지 실제 Alloy 로 확인한다.
# 모든 줄은 정확히 한 갈래로만 가야 한다 — 양쪽에 다 가면 중앙에 두 번 저장되고, 어느 쪽에도 없으면 사라진다.
# 사용: tests/journal-route-test.sh   (docker 필요)
set -euo pipefail
cd "$(dirname "$0")/.."
IMG=$(grep -oE 'grafana/alloy:v[0-9.]+' compose/docker-compose.yml | head -1)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# 기대갈래|transport|identifier|audit_type|본문  (빈 칸은 라벨 없음. 탭은 read 가 빈 칸을 합쳐 버려서 | 를 쓴다)
cat > "$T/cases.tsv" <<'CASES'
sec|journal|sshd||Accepted publickey for ec2-user from 10.32.20.68 port 40000 ssh2
sec|syslog|sudo||ec2-user : TTY=pts/1 ; PWD=/app ; USER=root ; COMMAND=/usr/bin/vi x
sec|syslog|su||pam_unix(su-l:session): session opened for user root
sec|syslog|cmdaudit||CMDAUDIT login=ec2-user user=root pwd=/ cmd=ls
sec|journal|usermod||change user 'tomcat' shell
sec|audit||CONFIG_CHANGE|op=remove_rule key="argos_exec" list=4 res=1
sec|audit||USER_LOGIN|pid=1 uid=0 auid=1000 msg='op=login acct="ec2-user" res=success'
sec|audit||SYSCALL|arch=c000003e syscall=257 success=yes exe="/usr/bin/vi" key="argos_sudoers"
lim|audit||SYSCALL|arch=c000003e syscall=59 success=yes exe="/usr/bin/ls" key="argos_exec"
lim|audit||EXECVE|argc=2 a0="ls" a1="-la"
lim|audit||PATH|item=0 name="/usr/bin/ls" inode=1
lim|journal|systemd||Started session-12.scope - Session 12 of User ec2-user.
lim|journal|sudo-helper||sudo 가 아닌 비슷한 이름은 상한 쪽
lim|kernel|||TCP: request_sock_TCP: Possible SYN flooding on port 443.
lim|journal|||식별자 없는 줄
CASES

# 라벨 조합마다 파일 하나 (loki.source.file 은 대상별로 라벨을 줄 수 있다)
targets=""; i=0
while IFS='|' read -r want tr id at body; do
  i=$((i+1)); printf '%s\n' "$body" > "$T/in$i.log"
  lb="__path__ = \"/t/in$i.log\", job = \"systemd-journal\", case = \"$want$i\""
  [ -n "$tr" ] && lb+=", transport = \"$tr\""
  [ -n "$id" ] && lb+=", identifier = \"$id\""
  [ -n "$at" ] && lb+=", audit_type = \"$at\""
  targets+="{${lb}}, "
done < "$T/cases.tsv"

# 갈래 하나만 떼어 echo 로 끝내는 설정을 만든다
run_branch() {
  local name=$1 out=$2
  {
    printf 'loki.source.file "t" {\n  targets = [%s]\n  forward_to = [loki.process.%s.receiver]\n  tail_from_end = false\n}\n' "${targets%, }" "$name"
    awk -v n="loki.process \"$name\" {" '$0==n{p=1} p{print} p&&/^}/{exit}' compose/config.alloy \
      | sed -e 's/forward_to = \[loki.process.mask.receiver\]/forward_to = [loki.echo.out.receiver]/' \
            -e 's/__LOG_RATE__/100/; s/__LOG_BURST__/1000/'
    printf 'loki.echo "out" {}\n'
  } > "$T/$name.alloy"
  docker run --rm -v "$T:/t" "$IMG" run --storage.path=/tmp/alloy "/t/$name.alloy" > "$T/$name.out" 2>&1 &
  local pid=$!; sleep 10; kill $pid 2>/dev/null; wait $pid 2>/dev/null || true
  grep -oE 'case=\\?"?(sec|lim)[0-9]+' "$T/$name.out" | grep -oE '(sec|lim)[0-9]+' | sort -u > "$out"
}
run_branch journal_security "$T/got_sec.txt"
run_branch journal_limit    "$T/got_lim.txt"

awk -F'|' '{print $1 NR}' "$T/cases.tsv" | grep '^sec' | sort > "$T/want_sec.txt"
awk -F'|' '{print $1 NR}' "$T/cases.tsv" | grep '^lim' | sort > "$T/want_lim.txt"
ok=1
diff -u "$T/want_sec.txt" "$T/got_sec.txt" || ok=0
diff -u "$T/want_lim.txt" "$T/got_lim.txt" || ok=0
if [ $ok = 1 ]; then echo "journal-route-test OK ($(wc -l < "$T/cases.tsv" | tr -d ' ') cases: 보안 $(wc -l < "$T/want_sec.txt" | tr -d ' ') / 상한 $(wc -l < "$T/want_lim.txt" | tr -d ' '))"
else echo "journal-route-test FAILED (위 diff: - 기대, + 실제)"; exit 1; fi
