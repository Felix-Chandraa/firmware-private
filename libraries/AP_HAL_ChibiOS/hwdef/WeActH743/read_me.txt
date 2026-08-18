Tools/scripts/build_bootloaders.py WeActH743

./waf distclean
./waf configure --board WeActH743

./waf plane

sudo dfu-util -a 0 -s 0x08000000:leave -D Tools/bootloaders/WeActH743_bl.bin
python3 Tools/scripts/uploader.py --port /dev/ttyACM0 build/WeActH743/bin/arduplane.apj
