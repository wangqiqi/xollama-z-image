#!/usr/bin/env bash
# 批量生成厂区监控画面（Z-Image Turbo @ xollama 22434）
set -u
API=http://localhost:22434/v1/images/generations
OUT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/原型/assets"

gen() { # $1=输出名 $2=prompt
  local f="$OUT/$1.jpg"
  if [ -s "$f" ]; then echo "skip $1"; return; fi
  curl -s -m 180 "$API" -H 'Content-Type: application/json' \
    -d "$(python3 - "$1" "$2" <<'PY'
import json,sys
print(json.dumps({"model":"mannix/z-image:turbo","size":"1280x720","prompt":sys.argv[2]}))
PY
)" | python3 -c "
import json,sys,base64
d=json.load(sys.stdin)
img=base64.b64decode(d['data'][0]['b64_json'])
open('$f','wb').write(img)
print('ok $1', len(img))
"
}

gen cam02-workshop "工厂生产车间内部安防监控摄像头俯拍画面，三名穿深蓝色工装、戴黄色安全帽的工人站在数控机床旁作业，金属加工设备整齐排列，黄色地面标线，室内顶灯照明，写实摄影"
gen cam03-warehouse "大型仓库内部安防监控摄像头俯拍画面，高位货架上堆满纸箱货物，一辆橙色叉车正在通道行驶，地面画有黄色警戒标线，仓库顶灯照明，写实摄影"
gen cam04-tankzone "化工厂储罐区安防监控摄像头俯拍画面，两座大型银色立式储罐，外围黄色护栏和红白警戒线，银色管道设备，黄昏暖色光线，无人员，写实摄影"
gen cam01-alert "工厂大门出入口安防监控摄像头俯拍画面，一辆黑色轿车逆行闯入出口车道，道闸栏杆横在车前，值班岗亭，白天自然光，写实摄影"
gen cam02-alert "工厂生产车间内部安防监控摄像头俯拍画面，一名穿深蓝色工装的黑发男子未戴安全帽，站在运转的数控机床旁伸手操作，旁边有戴黄色安全帽的工人，黄色地面标线，室内顶灯，写实摄影"
gen cam03-alert "大型仓库内部安防监控摄像头俯拍画面，货架通道深处冒出大量灰白色浓烟正在升腾扩散，纸箱货物堆放，无人员，仓库顶灯照明，写实摄影"
gen cam04-alert "化工厂储罐区安防监控摄像头俯拍画面，一名穿深色衣服的人正在翻越黄色护栏进入储罐警戒区域，银色立式储罐，红白警戒线，黄昏光线，写实摄影"
echo ALL-DONE
