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


// AXI DMA: S2MM_DMASR register bits
#define IOC_IRQ_SHIFT       12
#define DLY_IRQ_SHIFT       13
#define ERR_IRQ_SHIFT       14
#define IOC_IRQ_MASK        (1<<IOC_IRQ_SHIFT)
#define DLY_IRQ_MASK        (1<<DLY_IRQ_SHIFT)
#define ERR_IRQ_MASK        (1<<ERR_IRQ_SHIFT)



struct DMAregs
{
    uint32_t src_start;
    uint32_t src_status;
    uint32_t reserved_0x08;
    uint32_t reserved_0x0c;
    uint32_t reserved_0x10;
    uint32_t reserved_0x14;
    uint32_t src_addr;
    uint32_t src_addr_msb;
    uint32_t reserved_0x20;
    uint32_t reserved_0x24;
    uint32_t src_len_and_start_mm2s;
    uint32_t reserved_0x2c;

    uint32_t dst_start;
    uint32_t dst_status;
    uint32_t reserved_0x38;
    uint32_t reserved_0x3c;
    uint32_t reserved_0x30;
    uint32_t reserved_0x34;
    uint32_t dst_addr;
    uint32_t dst_addr_msb;
    uint32_t reserved_0x50;
    uint32_t reserved_0x54;
    uint32_t dst_len_and_start_s2mm;
    uint32_t reserved_0x5c;
};


void
DumpBuffer(uint32_t const *p_Buffer, size_t p_Count)
{
    for (size_t i = 0; i < p_Count; i++)
    {
        printf("%x ", p_Buffer[i]);
    }
    printf("\n");
}

int
main()
{

    int dh = open("/dev/mem", O_RDWR | O_SYNC); // Open /dev/mem which represents the whole physical memory
    uint32_t phy_src = 0x00010000;
    uint32_t phy_dst = 0x00020000;

    uint32_t* src_buffer = (uint32_t *) mmap(NULL, 65535, PROT_READ | PROT_WRITE, MAP_SHARED, dh, phy_src); // Memory map source address
    uint32_t* dst_buffer = (uint32_t *) mmap(NULL, 65535, PROT_READ | PROT_WRITE, MAP_SHARED, dh, phy_dst); // Memory map destination address

    // initizalize source buffer
    for (int i = 0; i < 31; i++)
    {
        src_buffer[i] = i;
    }

    // initialize destination buffer
    for (int i = 0; i < 31; i++)
    {
        dst_buffer[i] = 0xDEADBEEF;
    }

    try
    {
        UIO uio("/dev/uio4");

        Regs<DMAregs, 0> regs(uio);
        

        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);

        std::cout << "Resetting DMA\n";
        regs.mem->src_start = 0x00000004;
        regs.mem->dst_start = 0x00000004;

        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);


        /*
          std::cout << "Halting DMA\n";
          regs.mem->src_start = 0x00001000;
          regs.mem->dst_start = 0x00001000;
          printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
          printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
          printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);
        */
        
        std::cout << "Start DMA & enable both interrups\n";
        regs.mem->src_start = 0x00000001;
        regs.mem->dst_start = 0x00001001;
        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);

        regs.mem->src_addr = (uint32_t) phy_src;
        regs.mem->dst_addr = (uint32_t) phy_dst;

        /*
          printf("Setup addresses:\n");
          printf("SRC addr: %p\n", src_buffer);
          printf("Setup addresses: %x \n", (uint32_t) regs.mem->src_addr);
          PRINTF("DST ADDR: %P\N", DST_BUFFER);              //DST_PTR.GET());
        */

        for (int iteration = 1; iteration <= 3; iteration++)
        {
            uio.unmask_interrupt();

            // initialize source buffer
            for (int i = 0; i < 31; i++)
            {
                src_buffer[i] = (iteration << 8) + i;
            }

            std::cout << "set memory length and start dma\n";
            regs.mem->src_len_and_start_mm2s = 0x00000100;
            regs.mem->dst_len_and_start_s2mm = 0x00000100;       

            // busy-wait
            for (int j = 0; j < 10000000; j++)
            {  
                if ((j % 1000000) == 0) {
                    printf(".");
                }
            }
            printf("\n");

            uint32_t l_SrcStatus = regs.mem->src_status;
            printf("DMA MM2S IRQs: Err=%d Dly=%d IOC=%d\n",
                   (l_SrcStatus & ERR_IRQ_MASK) >> ERR_IRQ_SHIFT,
                   (l_SrcStatus & DLY_IRQ_MASK) >> DLY_IRQ_SHIFT,
                   (l_SrcStatus & IOC_IRQ_MASK) >> IOC_IRQ_SHIFT);
            if (l_SrcStatus & IOC_IRQ_MASK)
            {
                printf("!!! Got MM2S IOC interrupt\n");
            }

            uint32_t l_DstStatus = regs.mem->dst_status;
            printf("DMA S2MM IRQs: Err=%d Dly=%d IOC=%d\n",
                   (l_DstStatus & ERR_IRQ_MASK) >> ERR_IRQ_SHIFT,
                   (l_DstStatus & DLY_IRQ_MASK) >> DLY_IRQ_SHIFT,
                   (l_DstStatus & IOC_IRQ_MASK) >> IOC_IRQ_SHIFT);
            if (l_DstStatus & IOC_IRQ_MASK)
            {
                printf("!!! Got S2MM IOC interrupt\n");
            }

            printf("!!! IRQ count: %d\n", uio.get_irq_count());


            // clear interrupt flags by writing a 1 to the IOC_Irq bit
            std::cout << "Clear interrupts\n";
            regs.mem->src_status |= IOC_IRQ_MASK;
            regs.mem->dst_status |= IOC_IRQ_MASK;


            printf("Destination contents:\n");
            DumpBuffer(dst_buffer, 31);
        }

        printf("SRC_START  :   %x\n", (uint32_t) regs.mem->src_start);
        printf("SRC_STATUS :   %x\n", (uint32_t) regs.mem->src_status);
        printf("DST_STATUS :   %x\n", (uint32_t) regs.mem->dst_status);
    }
    catch (const std::runtime_error &e)
    {
        std::cerr << e.what();
    }

    return 0;
}

