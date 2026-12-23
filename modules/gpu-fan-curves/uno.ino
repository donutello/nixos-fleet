// Two 4-pin fan channels share Timer1 because it provides the fan specification's 25 kHz PWM on both outputs.
// Channel n drives main card n. Timer0 remains the 1 ms clock used by the watchdog, tachometers and serial failsafe.
//
// Channel  PWM output       Tachometer input
//   0      D10 (OC1B)       D4 (PD4)
//   1      D9  (OC1A)       D2 (PD2)
//
// Serial protocol, 115200 8N1:
//   S <d0> <d1>  set both duties in percent; '-' gives that channel the fixed fallback duty
//   R            report without changing a duty
//   reply: RPM <r0> <r1> DUTY <d0> <d1> FAILSAFE <0|1>

#include <avr/interrupt.h>
#include <avr/io.h>
#include <avr/power.h>
#include <avr/wdt.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define BAUD 115200
#define FAILSAFE_MS 10000
// tuned: each A100's fan starts from a standstill at 8%, so the fallback must move air without roaring at full speed.
#define FAILSAFE_DUTY 8
// Edges closer than 2 ms are PWM crosstalk rather than another tachometer pulse.
#define TACH_DEBOUNCE_MS 2
#define T1_TOP 320
#define NCH 2

static const uint8_t tach_bits[NCH] = {_BV(PD4), _BV(PD2)};

static volatile uint32_t ms;
static volatile uint16_t tach_count[NCH];
static uint8_t tach_last_ms[NCH];
static uint8_t pind_last;
static uint16_t rpm[NCH];
static uint8_t duty[NCH];
static uint8_t failsafe = 1;

ISR(TIMER0_COMPA_vect) { ms++; }

ISR(PCINT2_vect) {
  uint8_t now = PIND;
  uint8_t fell = pind_last & ~now;
  uint8_t tick = (uint8_t)ms;
  pind_last = now;
  for (uint8_t i = 0; i < NCH; i++) {
    if ((fell & tach_bits[i]) &&
        (uint8_t)(tick - tach_last_ms[i]) >= TACH_DEBOUNCE_MS) {
      tach_last_ms[i] = tick;
      tach_count[i]++;
    }
  }
}

static uint32_t millis(void) {
  uint32_t value;
  cli();
  value = ms;
  sei();
  return value;
}

static void set_duty(uint8_t channel, uint8_t percent) {
  duty[channel] = percent;
  uint16_t compare = (uint32_t)percent * T1_TOP / 100;
  if (channel == 0)
    OCR1B = compare;
  else
    OCR1A = compare;
}

static void uart_putc(char value) {
  while (!(UCSR0A & _BV(UDRE0))) {
  }
  UDR0 = value;
}

static void report(void) {
  char buffer[64];
  snprintf(buffer, sizeof buffer, "RPM %u %u DUTY %u %u FAILSAFE %u\r\n",
           rpm[0], rpm[1], duty[0], duty[1], failsafe);
  for (char *p = buffer; *p; p++)
    uart_putc(*p);
}

static uint8_t parse_duty(char **cursor, int *value) {
  char *p = *cursor;
  while (*p == ' ' || *p == '\t')
    p++;
  if (*p == '-') {
    *value = -1;
    *cursor = p + 1;
    return 1;
  }

  char *end;
  long parsed = strtol(p, &end, 10);
  if (end == p || parsed < 0 || parsed > 100)
    return 0;
  *value = (int)parsed;
  *cursor = end;
  return 1;
}

// Only a complete, valid S command feeds the failsafe timer or changes either output.
static uint8_t handle(char *line) {
  if (line[0] == 'R' && line[1] == 0) {
    report();
    return 0;
  }
  if (line[0] != 'S')
    return 0;

  int requested[NCH];
  char *cursor = line + 1;
  for (uint8_t i = 0; i < NCH; i++)
    if (!parse_duty(&cursor, &requested[i]))
      return 0;
  while (*cursor == ' ' || *cursor == '\t')
    cursor++;
  if (*cursor != 0)
    return 0;

  for (uint8_t i = 0; i < NCH; i++)
    set_duty(i, requested[i] < 0 ? FAILSAFE_DUTY : (uint8_t)requested[i]);
  failsafe = 0;
  report();
  return 1;
}

int main(void) {
  MCUSR = 0;
  wdt_enable(WDTO_2S);

  power_adc_disable();
  power_spi_disable();
  power_twi_disable();
  power_timer2_disable();

  DDRB |= _BV(PB1) | _BV(PB2);
  PORTD |= _BV(PD2) | _BV(PD4);

  TCCR0A = _BV(WGM01);
  TCCR0B = _BV(CS01) | _BV(CS00);
  OCR0A = 249;
  TIMSK0 = _BV(OCIE0A);

  // Phase-correct PWM at TOP 320 gives 16 MHz / (2 * 320) = 25 kHz.
  TCCR1A = _BV(COM1A1) | _BV(COM1B1) | _BV(WGM11);
  TCCR1B = _BV(WGM13) | _BV(CS10);
  ICR1 = T1_TOP;

  for (uint8_t i = 0; i < NCH; i++)
    set_duty(i, FAILSAFE_DUTY);

  pind_last = PIND;
  PCMSK2 = _BV(PCINT18) | _BV(PCINT20);
  PCICR = _BV(PCIE2);

  UCSR0A = _BV(U2X0);
  UBRR0 = (F_CPU / 8 + BAUD / 2) / BAUD - 1;
  UCSR0B = _BV(RXEN0) | _BV(TXEN0);

  sei();

  char line[32];
  uint8_t length = 0;
  uint32_t last_command = 0;
  uint32_t last_tach = 0;

  for (;;) {
    wdt_reset();
    uint32_t now = millis();

    if (UCSR0A & _BV(RXC0)) {
      char value = UDR0;
      if (value == '\n' || value == '\r') {
        line[length] = 0;
        if (length && handle(line))
          last_command = now;
        length = 0;
      } else if (length < sizeof line - 1) {
        line[length++] = value;
      }
    }

    if (now - last_tach >= 1000) {
      last_tach += 1000;
      cli();
      for (uint8_t i = 0; i < NCH; i++) {
        // Two tachometer pulses per revolution make one second's count thirty times the RPM.
        rpm[i] = tach_count[i] * 30;
        tach_count[i] = 0;
      }
      sei();
    }

    if (!failsafe && now - last_command >= FAILSAFE_MS) {
      failsafe = 1;
      for (uint8_t i = 0; i < NCH; i++)
        set_duty(i, FAILSAFE_DUTY);
    }
  }
}
