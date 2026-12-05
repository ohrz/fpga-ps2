#include <iostream>
#include <cstdint>
#include <atomic>
#include <unistd.h>
#include <array>
#include <memory>
#include "uio.h"

#include <stdio.h>
#include <stdlib.h>
#include <dirent.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <termios.h>
#include <sys/mman.h>


struct GPIOregs
{
    uint32_t data;
    uint32_t tri_data;
    uint32_t reserved_0x08;
    uint32_t reserved_0x0c;
    uint32_t reserved_0x10;
    uint32_t reserved_0x14;
    uint32_t reserved_0x18;
    uint32_t reserved_0x20;
};

int
main()
{

        UIO uio("/dev/uio4");

        Regs<GPIOregs, 0> regs(uio);
        

        printf("data          :   %x\n", (uint32_t) regs.mem->data);
        printf("tri_data      :   %x\n", (uint32_t) regs.mem->tri_data);
        printf("reserved_0x08 :   %x\n", (uint32_t) regs.mem->reserved_0x08);


	for (int i=1;i<10;i++)
	{

		printf("LED On \n");
		regs.mem->data = 0x00000001;
		
		sleep(1);
		
		printf("LED Off \n");
		regs.mem->data = 0x00000002;
		sleep(1);
	}

    return 0;
}

