#!/bin/bash
# 创建一个只用于本机签名的自签名证书，存入登录钥匙串。只需要运行一次。
# 固定用同一个证书签名，重新编译后系统才会保留已经授予的权限。
set -euo pipefail

NAME="VoiceInput Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

has_identity() {
  local list
  list="$(security find-identity -p codesigning)"
  [[ "$list" == *"\"$NAME\""* ]]
}

if has_identity; then
  echo "证书「${NAME}」已经存在，不需要再创建。"
  exit 0
fi

DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
chmod 700 "$DIR"

cat > "$DIR/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF

OPENSSL="${OPENSSL:-/usr/bin/openssl}"
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
  -config "$DIR/cert.conf" -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null

# OpenSSL 3 默认的加密方式钥匙串读不了，要加 -legacy；系统自带的 LibreSSL 不需要。
PASS="$("$OPENSSL" rand -hex 16)"
if [[ "$("$OPENSSL" version)" == "OpenSSL 3"* ]]; then
  "$OPENSSL" pkcs12 -export -legacy -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" -out "$DIR/id.p12" -passout "pass:$PASS"
else
  "$OPENSSL" pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" -out "$DIR/id.p12" -passout "pass:$PASS"
fi

security import "$DIR/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign

if has_identity; then
  echo "证书「${NAME}」已创建。接着运行：bash build.sh --install"
  echo "第一次签名时，系统会问能不能使用这个密钥，输入登录密码后点「始终允许」。"
else
  echo "证书导入后没有找到，请按 README 里的方法用「钥匙串访问」手动创建。" >&2
  exit 1
fi
