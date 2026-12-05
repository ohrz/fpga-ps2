# CPPFLAGS=-g -pthread -I/sw/include/root
CPPFLAGS= -O2 -fpermissive -Wunused-result

LDFLAGS=-g
# LDLIBS=-L/sw/lib/root -lCore -lCint -lRIO -lNet -lHist -lGraf -lGraf3d -lGpad -lTree -lRint \
#        -lPostscript -lMatrix -lPhysics -lMathCore -lThread -lz -L/sw/lib -lfreetype -lz \
#        -Wl,-framework,CoreServices -Wl,-framework,ApplicationServices -pthread -Wl,-rpath,/sw/lib/root \
#        -lm -ldl
LDLIBS=-lm -ldl

main:	main.o uio.o
	g++ $(LDFLAGS) -o main main.o uio.o $(LDLIBS)

main.o: main.cpp
	g++ $(CPPFLAGS) -c main.cpp

uio.o:	uio.cpp
	g++ $(CPPFLAGS) -c uio.cpp
