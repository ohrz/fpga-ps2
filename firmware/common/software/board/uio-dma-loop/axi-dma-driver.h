#define MM2S_CONTROL_REGISTER 0x00
#define MM2S_STATUS_REGISTER 0x04
#define MM2S_START_ADDRESS 0x18
#define MM2S_LENGTH 0x28

#define S2MM_CONTROL_REGISTER 0x30
#define S2MM_STATUS_REGISTER 0x34
#define S2MM_DESTINATION_ADDRESS 0x48
#define S2MM_LENGTH 0x58

unsigned int dma_set(unsigned int* dma_virtual_address, int offset, unsigned int value);
unsigned int dma_get(unsigned int* dma_virtual_address, int offset);
void dma_s2mm_status(unsigned int* dma_virtual_address);
void dma_mm2s_status(unsigned int* dma_virtual_address);
int dma_mm2s_sync(unsigned int* dma_virtual_address);
int dma_s2mm_sync(unsigned int* dma_virtual_address);

/* higher level functions */
int dma_init(unsigned int *p_VirtualAddress);
int dma_s2mm_enable(unsigned int *p_VirtualAddress);
int dma_mm2s_enable(unsigned int *p_VirtualAddress);
int dma_s2mm_setup(unsigned int *p_VirtualAddress, void *p_Buf);
int dma_mm2s_setup(unsigned int *p_VirtualAddress, void *p_Buf);
int dma_s2mm_start(unsigned int *p_VirtualAddress, uint32_t p_Size);
int dma_mm2s_start(unsigned int *p_VirtualAddress, uint32_t p_Size);
int dma_sync(unsigned int *p_VirtualAddress);
