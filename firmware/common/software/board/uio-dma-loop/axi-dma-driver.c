#include <stdio.h>
#include <stdint.h>

#include "udmabuf.h"
#include "axi-dma-driver.h"


unsigned int dma_set(unsigned int* dma_virtual_address, int offset, unsigned int value) {
    dma_virtual_address[offset>>2] = value;
}

unsigned int dma_get(unsigned int* dma_virtual_address, int offset) {
    return dma_virtual_address[offset>>2];
}

void dma_s2mm_status(unsigned int* dma_virtual_address) {
    unsigned int status = dma_get(dma_virtual_address, S2MM_STATUS_REGISTER);
    printf("Stream to memory-mapped status (0x%08x@0x%02x):", status, S2MM_STATUS_REGISTER);
    if (status & 0x00000001) printf(" halted"); else printf(" running");
    if (status & 0x00000002) printf(" idle");
    if (status & 0x00000008) printf(" SGIncld");
    if (status & 0x00000010) printf(" DMAIntErr");
    if (status & 0x00000020) printf(" DMASlvErr");
    if (status & 0x00000040) printf(" DMADecErr");
    if (status & 0x00000100) printf(" SGIntErr");
    if (status & 0x00000200) printf(" SGSlvErr");
    if (status & 0x00000400) printf(" SGDecErr");
    if (status & 0x00001000) printf(" IOC_Irq");
    if (status & 0x00002000) printf(" Dly_Irq");
    if (status & 0x00004000) printf(" Err_Irq");
    printf("\n");
}

void dma_mm2s_status(unsigned int* dma_virtual_address) {
    unsigned int status = dma_get(dma_virtual_address, MM2S_STATUS_REGISTER);
    printf("Memory-mapped to stream status (0x%08x@0x%02x):", status, MM2S_STATUS_REGISTER);
    if (status & 0x00000001) printf(" halted"); else printf(" running");
    if (status & 0x00000002) printf(" idle");
    if (status & 0x00000008) printf(" SGIncld");
    if (status & 0x00000010) printf(" DMAIntErr");
    if (status & 0x00000020) printf(" DMASlvErr");
    if (status & 0x00000040) printf(" DMADecErr");
    if (status & 0x00000100) printf(" SGIntErr");
    if (status & 0x00000200) printf(" SGSlvErr");
    if (status & 0x00000400) printf(" SGDecErr");
    if (status & 0x00001000) printf(" IOC_Irq");
    if (status & 0x00002000) printf(" Dly_Irq");
    if (status & 0x00004000) printf(" Err_Irq");
    printf("\n");
}

int dma_mm2s_sync(unsigned int* dma_virtual_address) {
    unsigned int mm2s_status =  dma_get(dma_virtual_address, MM2S_STATUS_REGISTER);
    while(!(mm2s_status & 1<<12) || !(mm2s_status & 1<<1) ){
        dma_s2mm_status(dma_virtual_address);
        dma_mm2s_status(dma_virtual_address);

        mm2s_status =  dma_get(dma_virtual_address, MM2S_STATUS_REGISTER);
    }
}

int dma_s2mm_sync(unsigned int* dma_virtual_address) {
    unsigned int s2mm_status = dma_get(dma_virtual_address, S2MM_STATUS_REGISTER);
    while(!(s2mm_status & 1<<12) || !(s2mm_status & 1<<1)){
        dma_s2mm_status(dma_virtual_address);
        dma_mm2s_status(dma_virtual_address);

        s2mm_status = dma_get(dma_virtual_address, S2MM_STATUS_REGISTER);
    }
}

/*
  Higher level DMA functions
*/

int dma_init(unsigned int *p_VirtualAddress) 
{
    printf("Resetting DMA\n");
    dma_set(p_VirtualAddress, S2MM_CONTROL_REGISTER, 4);
    //dma_s2mm_status(p_VirtualAddress);
    dma_set(p_VirtualAddress, MM2S_CONTROL_REGISTER, 4);
    //dma_mm2s_status(p_VirtualAddress);

    printf("Halting DMA\n");
    dma_set(p_VirtualAddress, S2MM_CONTROL_REGISTER, 0);
    //dma_s2mm_status(p_VirtualAddress);
    dma_set(p_VirtualAddress, MM2S_CONTROL_REGISTER, 0);
    //dma_mm2s_status(p_VirtualAddress);
    return 0;
}


int dma_s2mm_enable(unsigned int *p_VirtualAddress) 
{
    printf("Starting S2MM channel with all interrupts masked...\n");
    dma_set(p_VirtualAddress, S2MM_CONTROL_REGISTER, 0xf001);
    //dma_s2mm_status(p_VirtualAddress);
    return 0;
}


int dma_mm2s_enable(unsigned int *p_VirtualAddress) 
{
    printf("Starting MM2S channel with all interrupts masked...\n");
    dma_set(p_VirtualAddress, MM2S_CONTROL_REGISTER, 0xf001);
    //dma_mm2s_status(p_VirtualAddress);
    return 0;
}


int dma_s2mm_setup(unsigned int *p_VirtualAddress, void *p_Buf) 
{
    struct udmabuf *buf;
    buf = p_Buf;                 /* No pointer arithmetic on "void *" */

    printf("Writing destination address\n");
    //printf("0x%016lx\n", buf->phys_addr);
    /* attention: we write only 32 bits, instead of 64 bits */
    dma_set(p_VirtualAddress, S2MM_DESTINATION_ADDRESS, (uint32_t) buf->phys_addr); // Write destination address
    //dma_s2mm_status(p_VirtualAddress);

    dma_s2mm_enable(p_VirtualAddress);

    return 0;
}

int dma_mm2s_setup(unsigned int *p_VirtualAddress, void *p_Buf) 
{
    struct udmabuf *buf;
    buf = p_Buf;                 /* No pointer arithmetic on "void *" */

    printf("Writing source address...\n");
    //printf("0x%016lx\n", buf->phys_addr);
    /* attention: we write only 32 bits, instead of 64 bits */
    dma_set(p_VirtualAddress, MM2S_START_ADDRESS, (uint32_t)buf->phys_addr); // Write source address
    //dma_mm2s_status(p_VirtualAddress);

    dma_mm2s_enable(p_VirtualAddress);

    return 0;
}


int dma_s2mm_start(unsigned int *p_VirtualAddress, uint32_t p_Size) 
{
    printf("Writing S2MM transfer length...\n");
    dma_set(p_VirtualAddress, S2MM_LENGTH, p_Size);
    //dma_s2mm_status(p_VirtualAddress);
    return 0;
}

int dma_mm2s_start(unsigned int *p_VirtualAddress, uint32_t p_Size) 
{
    printf("Writing MM2S transfer length...\n");
    dma_set(p_VirtualAddress, MM2S_LENGTH, p_Size);
    //dma_mm2s_status(p_VirtualAddress);
    return 0;
}

int dma_sync(unsigned int *p_VirtualAddress) 
{
    printf("Waiting for MM2S synchronization...\n");
    dma_mm2s_sync(p_VirtualAddress);
    printf("Waiting for S2MM sychronization...\n");
    dma_s2mm_sync(p_VirtualAddress); // If this locks up make sure all memory ranges are assigned under Address Editor!
}
