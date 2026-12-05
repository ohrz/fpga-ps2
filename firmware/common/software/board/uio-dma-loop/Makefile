# CPPFLAGS=-g -pthread -I/sw/include/root
CPPFLAGS= -O2 -Wno-format-truncation -Wno-format-overflow

LDFLAGS=-g
# LDLIBS=-L/sw/lib/root -lCore -lCint -lRIO -lNet -lHist -lGraf -lGraf3d -lGpad -lTree -lRint \
#        -lPostscript -lMatrix -lPhysics -lMathCore -lThread -lz -L/sw/lib -lfreetype -lz \
#        -Wl,-framework,CoreServices -Wl,-framework,ApplicationServices -pthread -Wl,-rpath,/sw/lib/root \
#        -lm -ldl
LDLIBS=-lm -ldl

all:    main

main: main.o axi-dma-driver.o udmabuf.o uio.o
	gcc $(LDFLAGS) -o main main.o axi-dma-driver.o udmabuf.o uio.o $(LDLIBS)

main.o: main.c
	gcc $(CPPFLAGS) -c main.c

axi-dma-driver.o: axi-dma-driver.c axi-dma-driver.h
	gcc $(CPPFLAGS) -c axi-dma-driver.c

udmabuf.o: udmabuf.c udmabuf.h
	gcc $(CPPFLAGS) -c udmabuf.c

uio.o: uio.c uio.h
	gcc $(CPPFLAGS) -c uio.c


clean:
	rm -f *.o
	rm main


