#!/bin/bash
# compose/mask.alloy 의 패턴을 실제 Alloy 로 돌려 본다 — 가려져야 할 샘플과 가려지면 안 되는 샘플.
# 사용: tests/mask-test.sh   (docker 필요. grafana/alloy 이미지를 받아 loki.source.file → loki.process.mask → 파일로 쓴다)
set -euo pipefail
cd "$(dirname "$0")/.."
IMG=$(grep -oE 'grafana/alloy:v[0-9.]+' compose/docker-compose.yml | head -1)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# 입력: "기대결과<TAB>원문". 기대결과는 가려진 뒤 모습(그대로면 원문과 같게).
cat > "$T/cases.tsv" <<'CASES'
CMDAUDIT login=ssh user=jay tty=pts/0 pwd=/home/jay cmd=mysql -u root -p*** db	CMDAUDIT login=ssh user=jay tty=pts/0 pwd=/home/jay cmd=mysql -u root -pS3cret! db
cmd=curl -u admin:*** https://x.uc.ac.kr/api	cmd=curl -u admin:hunter2 https://x.uc.ac.kr/api
cmd=curl -H 'Authorization: Bearer ***' https://x	cmd=curl -H 'Authorization: Bearer eyJhbGciOiJIUzI1NiJ9abc' https://x
export AWS_SECRET_ACCESS_KEY=***	export AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
export AWS_ACCESS_KEY_ID=***	export AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE
{"user":"kim","password":"***","role":"admin"}	{"user":"kim","password":"pa55word","role":"admin"}
GET /login?userid=kim&token=***&next=/home HTTP/1.1	GET /login?userid=kim&token=abc123def456&next=/home HTTP/1.1
Cookie: JSESSIONID=***; theme=dark	Cookie: JSESSIONID=5F2A9C1B3D4E6F7A8B9C; theme=dark
EXECVE argc=4 a0="mysql" a1="-u" a2="root" a3="-p***"	EXECVE argc=4 a0="mysql" a1="-u" a2="root" a3="-pS3cret!"
회원가입 email=ho***@naver.com 처리	회원가입 email=hong.gildong@naver.com 처리
문의 연락처 010-***-*** 로 회신	문의 연락처 010-1234-5678 로 회신
학생 주민번호 900101-*** 확인	학생 주민번호 900101-1234567 확인
jumin=900101*** 은 가려야	jumin=9001011234567 은 가려야
card 4111-***-***-1111 결제	card 4111-1111-1111-1111 결제
Finished refresh-policy-routes@ens5.service - Refresh policy routes for ens5.	Finished refresh-policy-routes@ens5.service - Refresh policy routes for ens5.
Started session-1234.scope - Session 1234 of User ec2-user.	Started session-1234.scope - Session 1234 of User ec2-user.
cmd=find /var/log -name '*.log' -print	cmd=find /var/log -name '*.log' -print
cmd=docker run -p 8080:80 nginx	cmd=docker run -p 8080:80 nginx
Next credential rotation will be in 11.058010173 minutes	Next credential rotation will be in 11.058010173 minutes
ts=1765872000000 duration=0.0101234 user@ip-10-32-1-239	ts=1765872000000 duration=0.0101234 user@ip-10-32-1-239
Accepted publickey for ec2-user from 10.32.1.239 port 50102 ssh2: ED25519 SHA256:abc	Accepted publickey for ec2-user from 10.32.1.239 port 50102 ssh2: ED25519 SHA256:abc
pam_unix(sudo:session): session opened for user root(uid=0) by ec2-user(uid=1000)	pam_unix(sudo:session): session opened for user root(uid=0) by ec2-user(uid=1000)
CASES
# audit EXECVE 라벨이 붙은 줄 (16진수 인자 규칙은 audit_type="EXECVE" 에만 걸린다)
cat > "$T/cases_execve.tsv" <<'CASES'
argc=4 a0="mysql" a1="-u" a2="root" a3=***	argc=4 a0="mysql" a1="-u" a2="root" a3=2D706D792070617373
argc=3 a0="bash" a1="-c" a2=*** 	argc=3 a0="bash" a1="-c" a2=6563686F2068656C6C6F 
argc=2 a0="cat" a1_len=9000 a1[0]=*** a1[1]=***	argc=2 a0="cat" a1_len=9000 a1[0]=414243 a1[1]=444546
argc=3 a0="ls" a1="-la" a2="/tmp"	argc=3 a0="ls" a1="-la" a2="/tmp"
CASES
# 라벨 없는 SYSCALL 꼴 줄 — 레지스터 값 a0=… 는 가리면 안 된다
printf 'arch=c000003e syscall=59 success=yes a0=55d1c2e0 a1=7ffc12 a2=20 key="argos_exec"\tarch=c000003e syscall=59 success=yes a0=55d1c2e0 a1=7ffc12 a2=20 key="argos_exec"\n' >> "$T/cases.tsv"
cut -f2 "$T/cases.tsv" > "$T/in.log"
cut -f2 "$T/cases_execve.tsv" > "$T/in_execve.log"
{
  printf 'loki.source.file "t" {\n  targets = [{__path__ = "/t/in.log"}, {__path__ = "/t/in_execve.log", audit_type = "EXECVE"}]\n  forward_to = [loki.process.mask.receiver]\n  tail_from_end = false\n}\n'
  sed 's/forward_to = \[loki.write.loki.receiver\]/forward_to = [loki.echo.out.receiver]/' compose/mask.alloy
  printf 'loki.echo "out" {}\n'
} > "$T/config.alloy"
docker run --rm -v "$T:/t" "$IMG" run --storage.path=/tmp/alloy /t/config.alloy > "$T/out.txt" 2>&1 &
PID=$!; sleep 8; kill $PID 2>/dev/null; wait $PID 2>/dev/null || true
# loki.echo 는 entry="…" 형태로 찍는다. 순서가 뒤섞일 수 있어 집합으로 비교한다.
grep -o 'entry="[^"]*\(\\"[^"]*\)*"' "$T/out.txt" | sed -e 's/^entry="//' -e 's/"$//' -e 's/\\"/"/g' | sort > "$T/got.txt"
cat <(cut -f1 "$T/cases.tsv") <(cut -f1 "$T/cases_execve.tsv") | sort > "$T/want.txt"
if diff -u "$T/want.txt" "$T/got.txt"; then echo "mask-test OK ($(wc -l < "$T/want.txt") cases)"; else echo "mask-test FAILED"; exit 1; fi
